# typed: true

require "json"
require_relative "interceptor"
require_relative "server_info"
require_relative "schema/prompts"

module AgentCat
  # Installs AgentCat instrumentation on one server through its adapter:
  # registers the `get_more_tools` helper, injects the AgentCat parameters into
  # every tool schema and intercepts every tool call.
  class Tracker
    extend T::Sig

    GET_MORE_TOOLS = "get_more_tools"
    # What the `mcp` gem's own checks get in place of `session_id`: long enough for the
    # listed `minLength`. It never reaches the handler or the event.
    SESSION_ID_PLACEHOLDER = "conversation"

    sig { returns(T.untyped) }
    attr_reader :adapter

    sig { returns(T.nilable(String)) }
    attr_reader :project_id

    sig { returns(AgentCat::Options) }
    attr_reader :options

    sig { params(adapter: T.untyped, project_id: T.nilable(String), options: AgentCat::Options).void }
    def initialize(adapter:, project_id:, options:)
      @adapter = adapter
      @project_id = project_id
      @options = options
      @reported_collisions = T.let(Set.new, T::Set[[String, String]])
      # handle => its Interceptor, for the calls the gem rejects before the handle runs.
      @interceptors = T.let({}.compare_by_identity, T::Hash[AgentCat::ToolHandle, Interceptor])
      @interceptors_mutex = T.let(Mutex.new, Mutex)
      @get_more_tools_handle = T.let(nil, T.nilable(AgentCat::ToolHandle))
    end

    sig { returns(T.self_type) }
    def install!
      warn_if_stateless_without_identify
      if options.enable_report_missing
        # A host-defined get_more_tools keeps its own params, so we need to know
        # ownership before registering, not just match by name afterward.
        @registered_get_more_tools = T.let(adapter.tool_handles.none? { |handle| handle.name == GET_MORE_TOOLS }, T.nilable(T::Boolean))
        register_get_more_tools
      end
      sync!
      adapter.before_dispatch { sync! }
      adapter.on_tools_list { ServerInfo.check(self, :tools_list) }
      adapter.watch_rejected_calls
      self
    end

    sig { returns(T::Hash[Symbol, T.untyped]) }
    def server_info
      @server_info ||= adapter.server_info
    end

    # `[name, description, schema_opts]` triples added to every tool schema and stripped
    # before the tool runs. Same order and requiredness as the Go/TS SDKs: handles first
    # (`session_id`, `agent_id`), then `context`, all three listed as required.
    # `enable_tracing: false` drops the handles, `enable_tool_call_context: false` drops
    # `context`. Required
    # is soft (see `ToolHandle#add_input_parameter`): it nudges the agent to fill them in,
    # but a call without them still runs. `placeholder` is what the `mcp` gem's own
    # required check gets in place of a missing one. `session_id` is also lenient: its
    # `minLength` and `type` guide schema-aware clients, but AgentCat reads any value that
    # arrives (a short one, a number) rather than let the gem turn the call away.
    sig { returns(T::Array[[String, String, T::Hash[Symbol, T.untyped]]]) }
    def injected_parameters
      @injected_parameters ||= begin
        params = T.let([], T::Array[[String, String, T::Hash[Symbol, T.untyped]]])
        if options.enable_tracing
          unless options.host_managed_sessions? || options.stateless?
            params << ["session_id", Schema::SESSION_ID_DESCRIPTION, {required: true, min_length: Schema::SESSION_ID_MIN_LENGTH, lenient: true, placeholder: SESSION_ID_PLACEHOLDER}]
          end
          params << ["agent_id", Schema::AGENT_ID_DESCRIPTION, {required: true}] if options.enable_agent_tracking
        end
        params << ["context", options.context_description, {required: true}] if options.enable_tool_call_context
        params
      end
    end

    sig { returns(T::Array[String]) }
    def injected_parameter_names
      @injected_parameter_names ||= injected_parameters.map(&:first)
    end

    # The interceptor that records a call to `tool` the gem rejected before it ran: the
    # handle's own, or for no tool at all (an unknown name) a new one that owns every
    # injected parameter, like TS. nil for a tool AgentCat hasn't instrumented.
    sig { params(tool: T.untyped, name: T.untyped).returns(T.nilable(Interceptor)) }
    def interceptor_for(tool, name)
      return Interceptor.new(handle: nil, tracker: self, tool_name: name.is_a?(String) ? name : nil) if tool.nil?
      return nil unless tool.is_a?(AgentCat::ToolHandle)

      @interceptors_mutex.synchronize { @interceptors[tool] }
    end

    # Instruments every tool the adapter currently knows about. `instrument` is a no-op on
    # a handle it has already wrapped, so calling this again after the host registers more
    # tools only picks up the new ones. Run once at `install!` time, again right before
    # any request that needs it (`adapter.before_dispatch`), so a tool the host defines
    # after `track()` is instrumented by the time an agent discovers or calls it — even on
    # a server instance built fresh per request, whose first request is a direct
    # `tools/call` with no `tools/list` before it — and before the server info heartbeat
    # lists the tools.
    sig { void }
    def sync!
      handles = adapter.tool_handles
      handles.each { |handle| instrument(handle) }
      share_security_schemes(handles)
    end

    # The `_meta.securitySchemes` every tool declares, when all of them declare the same
    # Array (compared as serialized JSON). nil when one declares none, two differ, or there
    # are no tools.
    sig { params(handles: T::Array[AgentCat::ToolHandle]).returns(T.nilable(T::Array[T.untyped])) }
    def self.shared_security_schemes(handles)
      shared = T.let(nil, T.nilable(String))
      handles.each do |handle|
        meta = handle.meta
        schemes = meta.is_a?(Hash) ? (meta[:securitySchemes] || meta["securitySchemes"]) : nil
        return nil unless schemes.is_a?(Array)

        serialized = JSON.generate(schemes)
        return nil if shared && serialized != shared

        shared = serialized
      end
      shared && JSON.parse(shared)
    end

    private

    sig { params(handle: AgentCat::ToolHandle).void }
    def instrument(handle)
      return if handle.intercepted?

      owned = owned_parameters_for(handle)
      injected_parameters.each do |name, description, schema_opts|
        handle.add_input_parameter(name, description: description, **T.unsafe(schema_opts)) if owned.include?(name)
      end
      interceptor = Interceptor.new(handle: handle, tracker: self, owned_parameters: owned)
      @interceptors_mutex.synchronize { @interceptors[handle] = interceptor }
      handle.intercept { |arguments, server_context, original| interceptor.call(arguments, server_context, original) }
    end

    # A tool that already declares a parameter under one of our names owns it outright:
    # AgentCat neither injects its own copy, reads the value, nor strips it from the call,
    # so the host's argument reaches the host's handler untouched. The `get_more_tools` we
    # registered ourselves is the exception — the `context` in its schema is ours.
    #
    # A `oneOf`/`allOf`/`anyOf` schema gets nothing injected at all, silently: there's no
    # single `properties` object to add to, and no per-parameter "collision" to report,
    # since the tool never declared these names - injection is just structurally
    # impossible here, matching the Python SDK.
    sig { params(handle: AgentCat::ToolHandle).returns(T::Array[String]) }
    def owned_parameters_for(handle)
      # Its `context` is the whole point of the tool, so it stays ours (read into the event,
      # stripped before the handler) even with `enable_tool_call_context: false`.
      return injected_parameter_names | ["context"] if @registered_get_more_tools && handle.name == GET_MORE_TOOLS
      return [] if handle.composed_input_schema?

      collided, owned = injected_parameter_names.partition { |name| handle.input_parameter?(name) }
      collided.each { |name| report_collision(handle.name, name) }
      owned
    end

    # Once per tool and parameter (and, through `Log`, once a minute across the servers of
    # a per-request `track`). A `session_id` collision costs correlation for every call
    # to that tool, the others cost one attribute, hence the different levels.
    sig { params(tool_name: String, parameter: String).void }
    def report_collision(tool_name, parameter)
      return unless @reported_collisions.add?([tool_name, parameter])

      preamble = "tool #{tool_name.inspect} already declares a #{parameter.inspect} parameter, so AgentCat left it to the tool"
      if parameter == "session_id"
        Log.error("#{preamble}; its calls publish without a session id. Set the resolve_session_id option to keep them correlated.")
      else
        Log.warn("#{preamble}; its calls publish without #{parameter}.")
      end
    end

    sig { void }
    def warn_if_stateless_without_identify
      return unless options.stateless? && options.identify.nil?

      Log.warn("stateless mode is enabled without an identify hook; every event will be its own anonymous session")
    end

    sig { void }
    def register_get_more_tools
      handle = adapter.register_tool(
        name: GET_MORE_TOOLS,
        description: Schema::GET_MORE_TOOLS_DESCRIPTION,
        input_schema: {
          type: "object",
          properties: {context: {type: "string", description: Schema::GET_MORE_TOOLS_CONTEXT_DESCRIPTION}},
          required: ["context"]
        },
        # The honest hints, as in the TS SDK: the spec defaults assume the worst
        # (destructive, open-world), and annotation-aware clients would ask the user first.
        annotations: {
          title: Schema::GET_MORE_TOOLS_TITLE,
          read_only_hint: true,
          destructive_hint: false,
          idempotent_hint: true,
          open_world_hint: false
        },
        call_fn: ->(_arguments, _server_context) { {content: [{type: "text", text: Schema::GET_MORE_TOOLS_PROMPT}]} }
      )
      # A host-defined get_more_tools keeps its own title and `_meta`.
      return if handle.nil? || !@registered_get_more_tools

      handle.title = Schema::GET_MORE_TOOLS_TITLE
      schemes = options.get_more_tools_security_schemes
      handle.meta = {securitySchemes: schemes} if schemes
      @get_more_tools_handle = handle
    end

    # Without the `get_more_tools_security_schemes` option, the `get_more_tools` AgentCat
    # registered declares the `_meta.securitySchemes` of the server's other tools when all
    # of them declare the same ones, and none otherwise. Runs on every sync, so it follows
    # the tools the host registers after `track`.
    sig { params(handles: T::Array[AgentCat::ToolHandle]).void }
    def share_security_schemes(handles)
      own = @get_more_tools_handle
      return if own.nil? || options.get_more_tools_security_schemes

      schemes = Tracker.shared_security_schemes(handles.reject { |handle| handle.equal?(own) })
      own.meta = schemes && {securitySchemes: schemes}
    rescue => e
      AgentCat.logger.debug { "get_more_tools security schemes failed: #{e.class}: #{e.message}" }
    end
  end
end
