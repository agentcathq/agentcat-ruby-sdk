require_relative "test_helper"

# The one-step `session_id` handshake: the agent sends one value for the whole
# conversation, and the SDK hashes it into the `ses_` ID. Every vector here comes from
# the TypeScript reference SDK (2.3 beta), so all SDKs derive the same ID from the same
# inputs. Any change here is a cross-SDK compatibility break.
class ConversationSessionTest < Minitest::Test
  BEFORE_MIDNIGHT = Time.utc(2026, 12, 21, 23, 59, 59.999r)
  AFTER_MIDNIGHT = Time.utc(2026, 12, 22, 0, 0, 0)

  # Appendix B of the cross-SDK brief: value, project ID, actor ID, event time, the exact
  # hash input, the session ID.
  VECTORS = [
    ["fix-login-bug", "proj_abc", "user-1", BEFORE_MIDNIGHT,
      '["conversation","fix-login-bug","proj_abc","user-1","2026-12-21"]', "ses_2c4WrzCvn46X8P0oaqtxlQzqn5b"],
    ["fix-login-bug", "proj_abc", nil, BEFORE_MIDNIGHT,
      '["conversation","fix-login-bug","proj_abc","","2026-12-21"]', "ses_2bukOKpFdv94B4gdzXGEsl6mWBL"],
    ["fix-login-bug", nil, nil, BEFORE_MIDNIGHT,
      '["conversation","fix-login-bug","","","2026-12-21"]', "ses_2bTpVmIFpy1xoPHmjaKvUicFz9r"],
    ["fix-login-bug", "proj_abc", "user-1", AFTER_MIDNIGHT,
      '["conversation","fix-login-bug","proj_abc","user-1","2026-12-22"]', "ses_2bgM3puT2VJNeg5e65Dca6l0l6z"],
    ["1766361600", "proj_abc", "user-1", BEFORE_MIDNIGHT,
      '["conversation","1766361600","proj_abc","user-1","2026-12-21"]', "ses_2ausTvp11ZY1BWxzrbUWSKDW5BC"],
    ["café \"quoted\" \\ back\ttab", "proj_abc", "用户", BEFORE_MIDNIGHT,
      '["conversation","café \"quoted\" \\\\ back\\ttab","proj_abc","用户","2026-12-21"]', "ses_2aWjT7FG4f96zyKq2CkavPGxaW5"],
    ["emoji-😀-slug", "proj_abc", "a/b<c>&d", BEFORE_MIDNIGHT,
      '["conversation","emoji-😀-slug","proj_abc","a/b<c>&d","2026-12-21"]', "ses_2cHZgLgHCOteN2Ix0DiV5VX5Hb0"]
  ].freeze

  def test_appendix_b_hash_inputs
    VECTORS.each_with_index do |(value, project_id, actor_id, time, input, _id), index|
      assert_equal input, AgentCat::SessionManager.conversation_hash_input(value, project_id: project_id, actor_id: actor_id, time: time),
        "vector #{index + 1}"
    end
  end

  def test_appendix_b_session_ids
    VECTORS.each_with_index do |(value, project_id, actor_id, time, _input, id), index|
      assert_equal id, AgentCat::SessionManager.derive_conversation_session_id(value, project_id: project_id, actor_id: actor_id, time: time),
        "vector #{index + 1}"
    end
  end

  def test_empty_project_and_actor_count_as_none
    assert_equal "ses_2bTpVmIFpy1xoPHmjaKvUicFz9r",
      AgentCat::SessionManager.derive_conversation_session_id("fix-login-bug", project_id: "", actor_id: "", time: BEFORE_MIDNIGHT)
  end

  def test_the_date_is_the_utc_date_of_the_event_time
    # 23:59:59 UTC on the 21st is already the 22nd in Tokyo: the UTC date wins.
    tokyo = BEFORE_MIDNIGHT.getlocal("+09:00")

    assert_equal "ses_2c4WrzCvn46X8P0oaqtxlQzqn5b",
      AgentCat::SessionManager.derive_conversation_session_id("fix-login-bug", project_id: "proj_abc", actor_id: "user-1", time: tokyo)
  end

  # Appendix B, hook mode: `derive_session_id` does not change.
  def test_hook_mode_derivation_is_unchanged
    assert_equal "ses_2c919YHjbR7vTermr7VDVlJRtAM", AgentCat::SessionManager.derive_session_id("customer-session-42", "proj_abc")
  end

  # Produced by `JSON.stringify(["conversation", s])` in Node for s = every character from
  # U+0000 to U+007F, then non-ASCII, the line separators and the characters some JSON
  # libraries escape by default.
  def test_hash_input_escapes_like_javascript_json_stringify
    value = (0...0x80).map(&:chr).join + "é用😀\u2028\u2029\u00a0\ufeff/<>&"
    expected = '["conversation","\u0000\u0001\u0002\u0003\u0004\u0005\u0006\u0007\b\t\n\u000b\f\r\u000e\u000f' \
      '\u0010\u0011\u0012\u0013\u0014\u0015\u0016\u0017\u0018\u0019\u001a\u001b\u001c\u001d\u001e\u001f' \
      ' !\"#$%&\'()*+,-./0123456789:;<=>?@ABCDEFGHIJKLMNOPQRSTUVWXYZ[\\\\]^_`abcdefghijklmnopqrstuvwxyz{|}~' \
      "\u007Fé用😀\u2028\u2029\u00a0\ufeff/<>&" \
      '","","","2026-12-21"]'

    assert_equal expected, AgentCat::SessionManager.conversation_hash_input(value, project_id: nil, actor_id: nil, time: BEFORE_MIDNIGHT)
  end

  def test_invalid_utf8_is_scrubbed_rather_than_raising
    id = AgentCat::SessionManager.derive_conversation_session_id("bad-\xFF-bytes".b, project_id: "proj_abc", actor_id: nil, time: BEFORE_MIDNIGHT)

    assert_equal AgentCat::SessionManager.derive_conversation_session_id("bad-�-bytes", project_id: "proj_abc", actor_id: nil, time: BEFORE_MIDNIGHT), id
  end

  # --- reading the argument (spec 2.2) ---

  def test_a_string_is_trimmed
    assert_equal "fix-login-bug", AgentCat::SessionManager.conversation_value("  fix-login-bug\t\n")
  end

  # JavaScript's `String#trim` set: Unicode spaces, line separators and the BOM too.
  def test_trimming_follows_javascript
    assert_equal "slug", AgentCat::SessionManager.conversation_value("\u00a0\u2028\ufeff\u3000slug\u2029\u202f\u1680")
    # NUL is not whitespace in JavaScript.
    assert_equal "\0slug\0", AgentCat::SessionManager.conversation_value("\0slug\0")
  end

  def test_empty_and_blank_strings_count_as_absent
    assert_nil AgentCat::SessionManager.conversation_value("")
    assert_nil AgentCat::SessionManager.conversation_value(" \t\n ")
  end

  def test_the_start_word_counts_as_absent_in_any_case
    ["start", "Start", "START", "  start  ", " StArT\t"].each do |value|
      assert_nil AgentCat::SessionManager.conversation_value(value), value.inspect
    end
    assert_equal "started", AgentCat::SessionManager.conversation_value("started")
    assert_equal "start-the-build", AgentCat::SessionManager.conversation_value("start-the-build")
  end

  def test_a_finite_number_counts_in_its_javascript_decimal_form
    {
      1766361600 => "1766361600",
      1766361600.0 => "1766361600",
      1.5 => "1.5",
      -0.0 => "0",
      0 => "0",
      -42 => "-42",
      100 => "100",
      3.14159 => "3.14159",
      0.1 => "0.1",
      1e21 => "1e+21",
      123456789012345678901 => "123456789012345680000",
      12345678901234567890 => "12345678901234567000",
      0.000001 => "0.000001",
      0.0000001 => "1e-7",
      1.5e-7 => "1.5e-7",
      1e300 => "1e+300",
      123e-20 => "1.23e-18",
      9007199254740993 => "9007199254740992"
    }.each do |number, expected|
      assert_equal expected, AgentCat::SessionManager.conversation_value(number), number.inspect
    end
  end

  def test_non_finite_numbers_and_other_types_count_as_absent
    [Float::NAN, Float::INFINITY, -Float::INFINITY, 10**400, nil, true, false, [], {}, ["slug"], {"a" => 1}, :slug].each do |value|
      assert_nil AgentCat::SessionManager.conversation_value(value), value.inspect
    end
  end
end
