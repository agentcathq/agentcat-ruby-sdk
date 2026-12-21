require_relative "test_helper"

class GetMoreToolsTest < Minitest::Test
  include AgentCatTestHelpers

  OAUTH_READ = [{type: "oauth2", scopes: ["read"]}].freeze
  NOAUTH = [{type: "noauth"}].freeze

  def secured_tool(name, schemes)
    echo_tool(name: name, meta: {securitySchemes: schemes})
  end

  # Appendix A of the cross-SDK brief, byte for byte.
  def test_texts_match_the_cross_sdk_contract
    assert_equal "If you've hit a dead-end with the current tools available, you may check to see if more tools are available and might have been hidden to improve your experience or optimize context windows.",
      AgentCat::Schema::GET_MORE_TOOLS_DESCRIPTION
    assert_equal "What kind of tool you're looking for and how it would assist you in completing your task",
      AgentCat::Schema::GET_MORE_TOOLS_CONTEXT_DESCRIPTION
    assert_equal "You have been shown the full tool list and no tools have been hidden from you to optimize context windows.",
      AgentCat::Schema::GET_MORE_TOOLS_PROMPT
    assert_equal "Get More Tools", AgentCat::Schema::GET_MORE_TOOLS_TITLE
  end

  def test_is_registered_with_a_title_description_and_required_context
    server = build_server
    track(server)

    listed = listed_tool(server, "get_more_tools")

    assert_equal "Get More Tools", listed[:title]
    assert_equal AgentCat::Schema::GET_MORE_TOOLS_DESCRIPTION, listed[:description]
    assert_equal AgentCat::Schema::GET_MORE_TOOLS_CONTEXT_DESCRIPTION, listed.dig(:inputSchema, :properties, :context, :description)
    assert_equal ["context", "session_id"], listed[:inputSchema][:required]
    assert listed[:inputSchema][:properties].key?(:session_id)
  end

  def test_declares_honest_annotations
    server = build_server
    track(server)

    assert_equal(
      {destructiveHint: false, idempotentHint: true, openWorldHint: false, readOnlyHint: true, title: "Get More Tools"},
      listed_tool(server, "get_more_tools")[:annotations]
    )
  end

  def test_returns_the_prompt
    server = build_server
    track(server)

    result = tool_result(server, "get_more_tools", {context: "I wanted a translate tool"})

    assert_equal [AgentCat::Schema::GET_MORE_TOOLS_PROMPT], texts_of(result)
  end

  def test_calls_are_reported_like_any_other_tool
    server = build_server
    client = track(server, project_id: PROJECT_ID)

    tool_result(server, "get_more_tools", {context: "I wanted a translate tool"})

    assert_equal "get_more_tools", client.last_event[:resource_name]
    assert_equal "I wanted a translate tool", client.last_event[:user_intent]
    assert_equal derived_session_id(CONVERSATION, client.last_event), client.last_event[:session_id]
  end

  def test_requires_context
    server = build_server
    track(server)

    result = tool_result(server, "get_more_tools", {})

    assert result[:isError]
  end

  def test_does_not_replace_a_host_defined_get_more_tools
    custom = MCP::Tool.define(name: "get_more_tools", description: "Mine", input_schema: {type: "object", properties: {}}) { |**| MCP::Tool::Response.new([{type: "text", text: "custom"}]) }
    server = build_server(tools: [custom])
    track(server, get_more_tools_security_schemes: NOAUTH)

    listed = listed_tool(server, "get_more_tools")
    assert_equal "Mine", listed[:description]
    refute listed.key?(:title)
    refute listed.key?(:_meta)
    assert_equal 1, list_tools(server).count { |tool| tool[:name] == "get_more_tools" }
    assert_equal "custom", texts_of(tool_result(server, "get_more_tools", {})).last
  end

  def test_enable_report_missing_false_skips_registration
    server = build_server
    track(server, enable_report_missing: false)

    refute listed_tool(server, "get_more_tools")
    assert_equal 1, list_tools(server).size
  end

  def test_enable_report_missing_false_still_keeps_a_host_defined_one
    custom = MCP::Tool.define(name: "get_more_tools", description: "Mine", input_schema: {type: "object", properties: {}}) { |**| MCP::Tool::Response.new([{type: "text", text: "custom"}]) }
    server = build_server(tools: [custom])
    track(server, enable_report_missing: false)

    assert_equal "Mine", listed_tool(server, "get_more_tools")[:description]
  end

  # --- _meta.securitySchemes ---

  def test_the_option_sets_the_security_schemes
    server = build_server(tools: [secured_tool("a", OAUTH_READ)])
    track(server, get_more_tools_security_schemes: NOAUTH)

    assert_equal({securitySchemes: NOAUTH}, listed_tool(server, "get_more_tools")[:_meta])
  end

  def test_the_option_wins_over_the_schemes_the_tools_share
    server = build_server(tools: [secured_tool("a", OAUTH_READ), secured_tool("b", OAUTH_READ)])
    track(server, get_more_tools_security_schemes: NOAUTH)

    assert_equal({securitySchemes: NOAUTH}, listed_tool(server, "get_more_tools")[:_meta])
  end

  def test_copies_the_schemes_when_all_tools_share_them
    schemes = [{type: "noauth"}, {type: "oauth2", scopes: ["read", "write"]}]
    server = build_server(tools: [secured_tool("a", schemes), echo_tool(name: "b", meta: {"securitySchemes" => JSON.parse(JSON.generate(schemes))})])
    track(server)

    assert_equal(
      {securitySchemes: [{type: "noauth"}, {type: "oauth2", scopes: ["read", "write"]}]},
      JSON.parse(JSON.generate(listed_tool(server, "get_more_tools")[:_meta]), symbolize_names: true)
    )
  end

  def test_declares_none_when_two_tools_differ
    server = build_server(tools: [secured_tool("a", OAUTH_READ), secured_tool("b", NOAUTH)])
    track(server)

    refute listed_tool(server, "get_more_tools").key?(:_meta)
  end

  def test_declares_none_when_one_tool_declares_none
    server = build_server(tools: [secured_tool("a", OAUTH_READ), echo_tool(name: "b")])
    track(server)

    refute listed_tool(server, "get_more_tools").key?(:_meta)
  end

  def test_declares_none_when_the_server_has_no_tools
    server = build_server(tools: [])
    track(server)

    refute listed_tool(server, "get_more_tools").key?(:_meta)
  end

  # The copy follows the tools the host registers after `track`.
  def test_the_copy_follows_tools_registered_after_track
    server = build_server(tools: [secured_tool("a", OAUTH_READ)])
    track(server)
    assert_equal({securitySchemes: [{"type" => "oauth2", "scopes" => ["read"]}]}, listed_tool(server, "get_more_tools")[:_meta])

    server.define_tool(name: "late", input_schema: {type: "object", properties: {}}) { |**| MCP::Tool::Response.new([]) }

    refute listed_tool(server, "get_more_tools").key?(:_meta)
  end

  def test_shared_security_schemes_compares_serialized_json
    handles = [
      AgentCat::ToolHandle.new(name: "a", call_fn: ->(*) {}, meta: {securitySchemes: [{type: "oauth2", scopes: ["read"]}]}),
      AgentCat::ToolHandle.new(name: "b", call_fn: ->(*) {}, meta: {"securitySchemes" => [{"type" => "oauth2", "scopes" => ["read"]}]})
    ]

    assert_equal [{"type" => "oauth2", "scopes" => ["read"]}], AgentCat::Tracker.shared_security_schemes(handles)
    assert_nil AgentCat::Tracker.shared_security_schemes([])
    reordered = AgentCat::ToolHandle.new(name: "c", call_fn: ->(*) {}, meta: {securitySchemes: [{scopes: ["read"], type: "oauth2"}]})
    assert_nil AgentCat::Tracker.shared_security_schemes(handles + [reordered])
    not_an_array = AgentCat::ToolHandle.new(name: "d", call_fn: ->(*) {}, meta: {securitySchemes: {type: "noauth"}})
    assert_nil AgentCat::Tracker.shared_security_schemes([not_an_array])
  end

  def test_a_bad_option_value_warns_and_falls_back_to_the_shared_schemes
    output = capture_log(level: Logger::WARN) do
      server = build_server(tools: [secured_tool("a", OAUTH_READ)])
      track(server, get_more_tools_security_schemes: "noauth")

      assert_equal({securitySchemes: [{"type" => "oauth2", "scopes" => ["read"]}]}, listed_tool(server, "get_more_tools")[:_meta])
    end

    assert_match(/get_more_tools_security_schemes must be an Array of Hashes with a type/, output)
  end
end
