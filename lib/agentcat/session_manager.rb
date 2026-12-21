# typed: true

require "digest"
require "json"
require "securerandom"
require_relative "text"

module AgentCat
  # Builds "ses_<27-char base62 KSUID>" ids, same format the backend uses. A session ID is
  # always derived from a value (never random), so the same inputs give the same ID across
  # requests, processes and restarts, and a stateless server needs no stored state.
  class SessionManager
    PREFIX = "ses_"
    # The word of the earlier two-step handshake. A client with a cached schema can still
    # send it, so it counts as an absent `session_id`.
    START_SENTINEL = "start"
    # The `agentcat_session_version` tag of events from the one-step handshake.
    SESSION_VERSION = "2"
    KSUID_EPOCH = 1_400_000_000 # 2017-05-13T16:53:20Z, the standard KSUID epoch (seconds)
    # 2024-01-01T00:00:00Z in Unix milliseconds — the fixed epoch used for
    # deterministic (derived) session IDs, matching the Go/TypeScript SDKs.
    EPOCH_2024_MS = 1_704_067_200_000
    # Caps the deterministic timestamp offset at one year (same as the Go SDK).
    MAX_TIMESTAMP_OFFSET_MS = 365 * 24 * 60 * 60 * 1000
    BASE62_ALPHABET = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz"
    # JavaScript's `String#trim` set: the ASCII whitespace, the Unicode space separators,
    # the line and paragraph separators and the BOM. Ruby's `strip` also takes NUL and
    # leaves the Unicode ones, so the conversation value would hash differently.
    JS_WHITESPACE = "\t\n\v\f\r \u00a0\u1680\u2000-\u200a\u2028\u2029\u202f\u205f\u3000\ufeff"
    JS_TRIM = /\A[#{JS_WHITESPACE}]+|[#{JS_WHITESPACE}]+\z/
    # JavaScript writes a number in plain decimal from 1e-6 up to (not including) 1e21.
    JS_MAX_DECIMAL_EXPONENT = 21
    JS_MIN_DECIMAL_EXPONENT = -6

    class << self
      extend T::Sig

      # Shared by EventId (evt_): a KSUID body with a random payload.
      sig { params(prefix: String).returns(String) }
      def mint_id(prefix)
        "#{prefix}#{generate_ksuid}"
      end

      # Deterministically turns a host's own correlation id into a session id. Same
      # input always produces the same output, across processes and restarts, so
      # workers never split a session. Has to match the Go SDK's DeriveSessionID
      # byte-for-byte — if you touch this, check against the golden vectors.
      sig { params(customer_id: T.nilable(String), project_id: T.nilable(String)).returns(String) }
      def derive_session_id(customer_id, project_id = nil)
        ksuid_from_hash(project_id.to_s.empty? ? customer_id.to_s : "#{customer_id}:#{project_id}")
      end

      # The session ID of a conversation value the agent sent as `session_id`: a hash of
      # the value, the project, the identified user's given ID (when `identify` resolved
      # one) and the UTC date of the event. Known limits, accepted by design: a
      # conversation that crosses UTC midnight becomes two sessions, and anonymous callers
      # that send the same value on the same day share a session.
      sig { params(value: String, project_id: T.nilable(String), actor_id: T.nilable(String), time: Time).returns(String) }
      def derive_conversation_session_id(value, project_id:, actor_id:, time:)
        ksuid_from_hash(conversation_hash_input(value, project_id: project_id, actor_id: actor_id, time: time))
      end

      # The exact text that goes into SHA-256: a compact JSON array, so no part can imitate
      # another. It has to match JavaScript's `JSON.stringify` byte for byte: `"`, `\` and
      # control characters are escaped, non-ASCII, `/`, `<`, `>` and `&` are not.
      sig { params(value: String, project_id: T.nilable(String), actor_id: T.nilable(String), time: Time).returns(String) }
      def conversation_hash_input(value, project_id:, actor_id:, time:)
        parts = ["conversation", value, project_id.to_s, actor_id.to_s].map { |part| Text.scrub(part) }
        JSON.generate(parts << time.getutc.strftime("%Y-%m-%d"), ascii_only: false, script_safe: false)
      end

      # The conversation value in a `session_id` argument, or nil when it counts as absent.
      # A string is trimmed; a finite number counts in its JavaScript decimal form (agents
      # send Unix timestamps); any other type, an empty string or the `start` word of the
      # earlier handshake counts as absent.
      sig { params(raw: T.untyped).returns(T.nilable(String)) }
      def conversation_value(raw)
        value = case raw
        when String then js_trim(raw)
        when Integer, Float then js_number(raw)
        end
        return nil if value.nil? || value.empty? || start_sentinel?(value)

        value
      end

      sig { params(value: T.untyped).returns(T::Boolean).checked(:tests) }
      def start_sentinel?(value)
        return false unless value.is_a?(String)

        js_trim(value).downcase == START_SENTINEL
      end

      private

      sig { params(input: String).returns(String) }
      def ksuid_from_hash(input)
        hash = Digest::SHA256.digest(input)
        offset_ms = hash.byteslice(0, 4).unpack1("N") % MAX_TIMESTAMP_OFFSET_MS
        timestamp_seconds = (EPOCH_2024_MS + offset_ms) / 1000
        ksuid_seconds = timestamp_seconds - KSUID_EPOCH
        raw = [ksuid_seconds].pack("N") + hash.byteslice(4, 16)
        "#{PREFIX}#{base62_encode(raw)}"
      end

      sig { params(value: String).returns(String) }
      def js_trim(value)
        Text.scrub(value).gsub(JS_TRIM, "")
      end

      # JavaScript's `String(number)` for a number that came out of JSON. JavaScript reads
      # every JSON number as a double, so an Integer goes through Float first; a big one
      # loses its low digits the same way. nil for NaN and the infinities.
      sig { params(number: T.any(Integer, Float)).returns(T.nilable(String)) }
      def js_number(number)
        # Past Float::MAX JavaScript reads Infinity (and Ruby warns on `to_f`).
        return nil if number.is_a?(Integer) && number.bit_length > 1024

        float = number.to_f
        return nil unless float.finite?
        return "0" if float.zero?

        digits, point = shortest_digits(float.abs)
        sign = float.negative? ? "-" : ""
        sign + js_number_text(digits, point)
      end

      # Ruby's `Float#to_s` already prints the shortest digits that read back to the same
      # double, like JavaScript; only the layout differs. Returns those digits and the
      # position `point` of the decimal point: the value is 0.<digits> * 10**point.
      sig { params(float: Float).returns([String, Integer]) }
      def shortest_digits(float)
        mantissa, exponent = float.to_s.split("e")
        whole, fraction = T.must(mantissa).split(".")
        digits = "#{whole}#{fraction}"
        point = T.must(whole).length + exponent.to_i
        leading = digits[/\A0*/].to_s.length
        [digits[leading..].to_s.sub(/0+\z/, ""), point - leading]
      end

      # ECMAScript Number::toString, from the shortest digits.
      sig { params(digits: String, point: Integer).returns(String) }
      def js_number_text(digits, point)
        count = digits.length
        if point.between?(count, JS_MAX_DECIMAL_EXPONENT)
          digits + ("0" * (point - count))
        elsif point.positive? && point <= JS_MAX_DECIMAL_EXPONENT
          "#{digits[0, point]}.#{digits[point..]}"
        elsif point > JS_MIN_DECIMAL_EXPONENT && point <= 0
          "0.#{"0" * -point}#{digits}"
        else
          exponent = point - 1
          mantissa = (count == 1) ? digits : "#{digits[0]}.#{digits[1..]}"
          "#{mantissa}e#{exponent.negative? ? "-" : "+"}#{exponent.abs}"
        end
      end

      sig { returns(String) }
      def generate_ksuid
        timestamp = Time.now.to_i - KSUID_EPOCH
        raw = [timestamp].pack("N") + SecureRandom.random_bytes(16)
        base62_encode(raw)
      end

      sig { params(bytes: String).returns(String) }
      def base62_encode(bytes)
        number = bytes.unpack1("H*").to_i(16)
        chars = T.let([], T::Array[String])
        while number.positive?
          number, remainder = number.divmod(62)
          chars.unshift(T.must(BASE62_ALPHABET[remainder]))
        end
        chars.join.rjust(27, "0")
      end
    end
  end
end
