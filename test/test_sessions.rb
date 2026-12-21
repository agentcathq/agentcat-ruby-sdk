require_relative "test_helper"
require "minitest/mock"

# The one-step `session_id` handshake: the agent sends one value for the whole
# conversation, AgentCat hashes it (with the project, the identified user and the UTC
# date of the event) into the event's `ses_` ID, and the tool result reaches the agent
# unchanged. The derivation itself is pinned in test_conversation_session.rb.
class SessionsTest < Minitest::Test
  include AgentCatTestHelpers

  def rpc(server, name, arguments)
    response = server.handle({jsonrpc: "2.0", id: 2, method: "tools/call", params: {name: name, arguments: arguments}})
    AgentCat.flush(timeout: 1)
    response
  end

  # --- the injected schema ---

  # Appendix A.1-A.3 of the cross-SDK brief, byte for byte.
  def test_texts_match_the_cross_sdk_contract
    assert_equal "Maintains state across tool calls in one conversation. If you have a stable identifier you keep for this conversation or agentic task, use that for this field. Otherwise make up a short goal related slug. This value should be kept the same for future tool calls in this conversation. Leave out personal or sensitive details.",
      AgentCat::Schema::SESSION_ID_DESCRIPTION
    assert_equal "Agent handle. This server cannot tell concurrent agents apart on its own; agent_id is how your calls are attributed to you. It is a self-chosen identifier in the spirit of a User-Agent string — join your model version, your harness name, and a short suffix of 4-6 letters or digits, with '|'. Example: opus-4.80-1m|claude-code|k3n9x. Choose the suffix once at the start of your task and keep the same exact value for the whole task; a new task gets a fresh suffix. agent_id identifies exactly one agent and is never inherited: a subagent you spawn generates a new one rather than carrying yours, and if you were spawned by another agent, generate your own rather than reusing your parent's. A call without agent_id cannot be attributed to you.",
      AgentCat::Schema::AGENT_ID_DESCRIPTION
    assert_equal "Explain why you are calling this tool and how it fits into the user's overall goal. This parameter is used to improve responses and provide guided error messages when possible. Provide 15-25 words and never use first person ('I', 'we', 'you') - maintain third-person perspective. NEVER include sensitive information such as credentials, passwords, or personal data. Example (20 words): \"Searching across the organization's repositories to find all open issues related to performance complaints and latency issues for team prioritization.\"",
      AgentCat::Schema::CONTEXT_DESCRIPTION
    assert_equal 8, AgentCat::Schema::SESSION_ID_MIN_LENGTH
  end

  def test_session_id_is_a_required_string_with_min_length_and_no_pattern
    server = build_server
    track(server, enable_agent_tracking: true)

    schema = listed_tool(server, "echo")[:inputSchema]

    assert_equal({type: "string", minLength: 8, description: AgentCat::Schema::SESSION_ID_DESCRIPTION}, schema[:properties][:session_id])
    assert_equal({type: "string", description: AgentCat::Schema::AGENT_ID_DESCRIPTION}, schema[:properties][:agent_id])
    assert_includes schema[:required], "session_id"
    assert_includes schema[:required], "agent_id"
  end

  # --- supplied values ---

  def test_a_supplied_value_derives_the_session_and_leaves_the_result_unchanged
    server = build_server
    client = track(server, project_id: PROJECT_ID)

    result = tool_result(server, "echo", {msg: "hello", session_id: "fix-login-bug"})

    assert_equal({content: [{type: "text", text: "hello"}], isError: false}, result)
    event = client.last_event
    assert_equal derived_session_id("fix-login-bug", event), event[:session_id]
    assert_equal "supplied", event[:tags]["agentcat_session_id_source"]
    assert_equal "2", event[:tags]["agentcat_session_version"]
    assert_equal "fix-login-bug", event[:tags]["agentcat_session_key"]
    # The event records the raw request, the value included.
    assert_equal "fix-login-bug", event[:parameters]["arguments"]["session_id"]
  end

  def test_the_same_value_gives_the_same_session_and_another_value_another
    server = build_server
    client = track(server, project_id: PROJECT_ID)

    tool_result(server, "echo", {msg: "1", session_id: "fix-login-bug"})
    tool_result(server, "echo", {msg: "2", session_id: "  fix-login-bug  "})
    tool_result(server, "echo", {msg: "3", session_id: "write-the-docs"})

    first, second, third = client.events.last(3).map { |event| event[:session_id] }
    assert_equal first, second
    refute_equal first, third
    assert(client.events.last(3).all? { |event| session_id?(event[:session_id]) })
  end

  def test_the_value_is_trimmed_before_hashing_and_tagging
    server = build_server
    client = track(server, project_id: PROJECT_ID)

    tool_result(server, "echo", {msg: "hello", session_id: "\t fix-login-bug \n"})

    assert_equal derived_session_id("fix-login-bug", client.last_event), client.last_event[:session_id]
    assert_equal "fix-login-bug", client.last_event[:tags]["agentcat_session_key"]
  end

  # Agents send Unix timestamps; a number counts in its decimal form, even through the
  # gem's own argument validation (the schema says string).
  def test_a_number_counts_in_its_decimal_form
    server = build_server
    client = track(server, project_id: PROJECT_ID)

    result = tool_result(server, "echo", {msg: "hello", session_id: 1766361600})

    refute result[:isError]
    assert_equal derived_session_id("1766361600", client.last_event), client.last_event[:session_id]
    assert_equal "1766361600", client.last_event[:tags]["agentcat_session_key"]
  end

  # `minLength: 8` is in the schema only: the gem's own validation does not turn a short
  # value away, and AgentCat hashes it like any other.
  def test_a_value_shorter_than_min_length_is_still_accepted
    server = build_server
    client = track(server, project_id: PROJECT_ID)

    result = tool_result(server, "echo", {msg: "hello", session_id: "abc"})

    assert_equal ["hello"], texts_of(result)
    assert_equal derived_session_id("abc", client.last_event), client.last_event[:session_id]
  end

  def test_full_schema_validation_does_not_reject_the_session_value
    configuration = MCP::Configuration.new(validate_tool_call_arguments: true)
    server = MCP::Server.new(name: "test", tools: [echo_tool], configuration: configuration)
    client = track(server, project_id: PROJECT_ID)

    ["abc", 42, "start", "a-long-enough-value"].each do |value|
      response = rpc(server, "echo", {msg: "hi", session_id: value})
      refute response[:result][:isError], "#{value.inspect}: #{response[:result][:content].inspect}"
    end
    # The tool's own constraints still apply.
    response = rpc(server, "echo", {msg: 5, session_id: "a-long-enough-value"})
    assert response[:result][:isError]
    assert_equal 5, client.events.size
  end

  # The actor is part of the hash: `identify` settles before the session is derived.
  def test_the_identified_user_is_part_of_the_hash
    server = build_server
    identify = ->(tool_call) { AgentCat::UserIdentity.new(user_id: tool_call.arguments["msg"]) }
    client = track(server, project_id: PROJECT_ID, identify: identify)

    tool_result(server, "echo", {msg: "user-1", session_id: "fix-login-bug"})
    tool_result(server, "echo", {msg: "user-2", session_id: "fix-login-bug"})

    first, second = client.events.last(2)
    assert_equal derived_session_id("fix-login-bug", first, actor_id: "user-1"), first[:session_id]
    assert_equal derived_session_id("fix-login-bug", second, actor_id: "user-2"), second[:session_id]
    refute_equal first[:session_id], second[:session_id]
  end

  def test_an_identify_hook_that_returns_nothing_hashes_an_empty_actor
    server = build_server
    client = track(server, project_id: PROJECT_ID, identify: ->(*) {})

    tool_result(server, "echo", {msg: "hello", session_id: "fix-login-bug"})

    assert_equal derived_session_id("fix-login-bug", client.last_event), client.last_event[:session_id]
  end

  # agent_id is not part of the hash and is not echoed anywhere in the result.
  def test_agent_id_goes_out_as_tags_only
    tool = echo_tool(output_schema: {type: "object", properties: {echo: {type: "string"}}}) do |msg:, **|
      MCP::Tool::Response.new([{type: "text", text: msg}], structured_content: {echo: msg})
    end
    server = build_server(tools: [tool])
    client = track(server, project_id: PROJECT_ID, enable_agent_tracking: true)

    result = tool_result(server, "echo", {msg: "hi", session_id: "fix-login-bug", agent_id: "opus|cli|k3n9x"})

    assert_equal({content: [{type: "text", text: "hi"}], structuredContent: {echo: "hi"}, isError: false}, result)
    assert_equal derived_session_id("fix-login-bug", client.last_event), client.last_event[:session_id]
    assert_equal "opus|cli|k3n9x", client.last_event[:tags]["agentcat_agent_id"]
    assert_equal "supplied", client.last_event[:tags]["agentcat_agent_id_source"]
  end

  def test_symbol_keyed_arguments_are_recognised_on_direct_calls
    server = build_server
    client = track(server, project_id: PROJECT_ID)

    response = server.tools["echo"].call(msg: "hi", session_id: "fix-login-bug")
    AgentCat.flush(timeout: 1)

    assert_equal [{type: "text", text: "hi"}], response.content
    assert_equal derived_session_id("fix-login-bug", client.last_event), client.last_event[:session_id]
  end

  # --- absent values ---

  def test_absent_empty_start_and_unusable_values_leave_the_event_without_a_session
    server = build_server
    client = track(server, project_id: PROJECT_ID)

    [{}, {session_id: ""}, {session_id: "   "}, {session_id: "start"}, {session_id: "START"}, {session_id: nil}, {session_id: true}, {session_id: ["a-slug-in-a-list"]}].each do |extra|
      response = server.tools["echo"].call(msg: "hi", **extra)
      AgentCat.flush(timeout: 1)

      assert_equal [{type: "text", text: "hi"}], response.content, extra.inspect
      event = client.last_event
      assert_nil event.fetch(:session_id), extra.inspect
      assert_equal "omitted", event[:tags]["agentcat_session_id_source"], extra.inspect
      assert_equal "2", event[:tags]["agentcat_session_version"], extra.inspect
      refute event[:tags].key?("agentcat_session_key"), extra.inspect
    end
  end

  # A client with a cached schema of the earlier handshake still sends `start`; it goes
  # through the gem's validation and leaves the result unchanged.
  def test_start_through_the_gem_is_omitted_and_adds_nothing_to_the_result
    tool = echo_tool(output_schema: {type: "object", properties: {echo: {type: "string"}}}) do |msg:, **|
      MCP::Tool::Response.new([{type: "text", text: msg}], structured_content: {echo: msg})
    end
    server = build_server(tools: [tool])
    client = track(server, project_id: PROJECT_ID)

    result = tool_result(server, "echo", {msg: "hello", session_id: "start"})

    assert_equal({content: [{type: "text", text: "hello"}], structuredContent: {echo: "hello"}, isError: false}, result)
    assert_nil client.last_event.fetch(:session_id)
    assert_equal "omitted", client.last_event[:tags]["agentcat_session_id_source"]
  end

  # The old `ses_` shape means nothing special any more: it is a value like any other.
  def test_an_old_ses_id_is_hashed_like_any_value
    server = build_server
    client = track(server, project_id: PROJECT_ID)
    old_id = "ses_2c4WrzCvn46X8P0oaqtxlQzqn5b"

    tool_result(server, "echo", {msg: "hello", session_id: old_id})

    assert_equal derived_session_id(old_id, client.last_event), client.last_event[:session_id]
    refute_equal old_id, client.last_event[:session_id]
  end

  def test_results_are_never_decorated
    hash_tool = echo_tool(name: "hash") { |msg:, **| {content: [{type: "text", text: msg}], structuredContent: {echo: msg}} }
    error_tool = echo_tool(name: "error") { |msg:, **| MCP::Tool::Response.new([{type: "text", text: msg}], error: true) }
    server = build_server(tools: [hash_tool, error_tool])
    track(server, project_id: PROJECT_ID, enable_agent_tracking: true)

    [nil, "start", "fix-login-bug"].each do |value|
      arguments = {msg: "hi", agent_id: "agent-1"}
      arguments[:session_id] = value if value

      assert_equal({content: [{type: "text", text: "hi"}], structuredContent: {echo: "hi"}}, rpc(server, "hash", arguments)[:result])
      assert_equal({content: [{type: "text", text: "hi"}], isError: true}, rpc(server, "error", arguments)[:result])
    end
  end

  # --- hook mode ---

  def test_host_resolved_sessions_suppress_injection_and_are_reported
    server = build_server
    resolver = ->(tool_call) { "host-#{tool_call.arguments["msg"]}" }
    client = track(server, project_id: PROJECT_ID, resolve_session_id: resolver)

    refute listed_tool(server, "echo")[:inputSchema][:properties].key?(:session_id)

    result = tool_result(server, "echo", {msg: "hello"})

    assert_equal({content: [{type: "text", text: "hello"}], isError: false}, result)
    # Derived deterministically from the host correlation id "host-hello" (golden
    # vector pinned to the Go SDK), never reported verbatim.
    assert_equal "ses_2brEm6m7DoKUNNy6eirTf6ARaxy", client.last_event[:session_id]
    assert_equal "hook", client.last_event[:tags]["agentcat_session_id_source"]
    refute client.last_event[:tags].key?("agentcat_session_version")
    refute client.last_event[:tags].key?("agentcat_session_key")
  end

  def test_a_failing_host_resolver_leaves_the_event_without_a_session
    server = build_server
    client = track(server, project_id: PROJECT_ID, resolve_session_id: ->(*) { raise "boom" })

    result = tool_result(server, "echo", {msg: "hello"})

    assert_equal ["hello"], texts_of(result)
    assert_nil client.last_event.fetch(:session_id)
    assert_equal "omitted", client.last_event[:tags]["agentcat_session_id_source"]
  end

  def test_a_blank_or_nil_host_resolver_leaves_the_event_without_a_session
    [->(*) { "" }, ->(*) { "  " }, ->(*) {}].each do |resolver|
      server = build_server
      client = track(server, project_id: PROJECT_ID, resolve_session_id: resolver)

      tool_result(server, "echo", {msg: "hello"})

      assert_nil client.last_event.fetch(:session_id)
      assert_equal "omitted", client.last_event[:tags]["agentcat_session_id_source"]
    end
  end

  def test_a_host_resolver_that_times_out_leaves_the_event_without_a_session
    server = build_server
    client = track(server, project_id: PROJECT_ID, hook_timeout: 0.05, resolve_session_id: ->(*) { sleep 1 })

    tool_result(server, "echo", {msg: "hello"})

    assert_nil client.last_event.fetch(:session_id)
    assert_equal "omitted", client.last_event[:tags]["agentcat_session_id_source"]
  end

  def test_host_resolver_derives_a_stable_session_across_calls
    server = build_server
    resolver = ->(tool_call) { "chat-#{tool_call.arguments["msg"]}" }
    client = track(server, project_id: PROJECT_ID, resolve_session_id: resolver)

    tool_result(server, "echo", {msg: "12345"})
    tool_result(server, "echo", {msg: "12345"})
    tool_result(server, "echo", {msg: "99999"})

    assert_equal client.events[-3][:session_id], client.events[-2][:session_id]
    assert session_id?(client.events[-1][:session_id])
    refute_equal client.events[-2][:session_id], client.events[-1][:session_id]
  end

  def test_host_resolver_trims_whitespace_before_deriving
    server = build_server
    client = track(server, project_id: PROJECT_ID, resolve_session_id: ->(*_) { "  hosted-id\t" })

    tool_result(server, "echo", {msg: "hello"})

    assert_equal AgentCat::SessionManager.derive_session_id("hosted-id", PROJECT_ID), client.last_event[:session_id]
  end

  # --- foreign and stateless ---

  def test_a_tool_that_declares_its_own_session_id_keeps_it
    received = nil
    owner = MCP::Tool.define(name: "owner", input_schema: {type: "object", properties: {session_id: {type: "string"}}, required: ["session_id"]}) do |session_id:, **|
      received = session_id
      MCP::Tool::Response.new([{type: "text", text: session_id}])
    end
    server = build_server(tools: [owner])
    client = track(server, project_id: PROJECT_ID)

    result = tool_result(server, "owner", {session_id: "host-owned"})

    assert_equal "host-owned", received
    assert_equal ["host-owned"], texts_of(result)
    assert_nil client.last_event.fetch(:session_id)
    assert_equal "foreign", client.last_event[:tags]["agentcat_session_id_source"]
    refute client.last_event[:tags].key?("agentcat_session_key")
  end

  def test_stateless_mode_has_no_session
    server = build_server
    client = track(server, project_id: PROJECT_ID, stateless: true)

    tool_result(server, "echo", {msg: "hello"})

    assert_nil client.last_event.fetch(:session_id)
    assert_equal "stateless", client.last_event[:tags]["agentcat_session_id_source"]
  end

  # --- the event time ---

  # The date in the hash is the UTC date of the event's own timestamp.
  def test_the_session_uses_the_utc_date_of_the_event
    server = build_server
    client = track(server, project_id: PROJECT_ID)
    before_midnight = Time.utc(2026, 12, 21, 23, 59, 59.999r)

    Time.stub(:now, before_midnight) { tool_result(server, "echo", {msg: "hello", session_id: "fix-login-bug"}) }

    event = client.last_event
    assert_equal "2026-12-21T23:59:59.999Z", event[:timestamp]
    assert_equal AgentCat::SessionManager.derive_conversation_session_id("fix-login-bug", project_id: PROJECT_ID, actor_id: nil, time: before_midnight),
      event[:session_id]
  end

  def test_a_conversation_that_crosses_utc_midnight_becomes_two_sessions
    server = build_server
    client = track(server, project_id: PROJECT_ID)

    Time.stub(:now, Time.utc(2026, 12, 21, 23, 59, 59)) { tool_result(server, "echo", {msg: "1", session_id: "fix-login-bug"}) }
    Time.stub(:now, Time.utc(2026, 12, 22, 0, 0, 1)) { tool_result(server, "echo", {msg: "2", session_id: "fix-login-bug"}) }

    refute_equal client.events[-2][:session_id], client.events[-1][:session_id]
  end
end
