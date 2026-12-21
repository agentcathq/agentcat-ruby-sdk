require_relative "test_helper"

class ToolHandleTest < Minitest::Test
  include AgentCatTestHelpers

  def build_handle(**overrides)
    defaults = {name: "t", description: "A tool", call_fn: ->(arguments, server_context) { [arguments, server_context] }}
    AgentCat::ToolHandle.new(**defaults, **overrides)
  end

  def test_add_input_parameter_keeps_hash_schemas_as_hashes
    handle = build_handle(input_schema: {"type" => "object", "properties" => {"msg" => {"type" => "string"}}})

    handle.add_input_parameter("context", description: "why")
    handle.add_input_parameter(:context, description: "ignored")

    assert_kind_of Hash, handle.input_schema
    assert_equal({type: "string", description: "why"}, handle.input_schema[:properties][:context])
    assert_equal({type: "string"}, handle.input_schema[:properties][:msg])
    assert handle.input_parameter?("context")
    refute handle.input_parameter?("session_id")
  end

  def test_add_input_parameter_rebuilds_mcp_input_schemas
    handle = build_handle(input_schema: MCP::Tool::InputSchema.new(type: "object", properties: {msg: {type: "string"}}))

    handle.add_input_parameter("session_id", description: "sid")

    assert_kind_of MCP::Tool::InputSchema, handle.input_schema
    assert_equal({type: "string", description: "sid"}, handle.to_h[:inputSchema][:properties][:session_id])
    refute handle.input_schema.missing_required_arguments?({msg: "x"})
  end

  def test_min_length_is_listed_and_lenient_names_never_fail_the_gems_validation
    handle = build_handle(input_schema: MCP::Tool::InputSchema.new(type: "object", properties: {msg: {type: "string"}}, required: ["msg"]))

    handle.add_input_parameter("session_id", description: "sid", required: true, min_length: 8, lenient: true, placeholder: "conversation")

    assert_equal({type: "string", minLength: 8, description: "sid"}, handle.to_h[:inputSchema][:properties][:session_id])
    assert_equal ["msg", "session_id"], handle.to_h[:inputSchema][:required]
    [{msg: "x"}, {msg: "x", session_id: "abc"}, {msg: "x", session_id: 42}, {"msg" => "x", "session_id" => nil}].each do |arguments|
      assert_nil handle.input_schema.validate_arguments(arguments), arguments.inspect
    end
    # The tool's own constraints still apply.
    assert_raises(MCP::Tool::InputSchema::ValidationError) { handle.input_schema.validate_arguments({msg: 5, session_id: "abc"}) }
  end

  def test_setup_restores_schema_constraints_after_a_missing_member
    members = AgentCat::PrivateMembers
    members.missing!(members::INPUT_SCHEMA_MISSING_REQUIRED_ARGUMENTS)
    refute members.enabled?(:soft_required)

    setup

    handle = build_handle(input_schema: MCP::Tool::InputSchema.new(type: "object", properties: {}))
    handle.add_input_parameter("code", min_length: 8)

    assert_equal({type: "string", minLength: 8}, handle.to_h[:inputSchema][:properties][:code])
    assert_raises(MCP::Tool::InputSchema::ValidationError) { handle.input_schema.validate_arguments({code: "abc"}) }
  end

  # Without `lenient`, a listed constraint is still enforced by the gem.
  def test_a_min_length_without_lenient_is_enforced
    handle = build_handle(input_schema: MCP::Tool::InputSchema.new(type: "object", properties: {}))

    handle.add_input_parameter("code", min_length: 8)

    assert_raises(MCP::Tool::InputSchema::ValidationError) { handle.input_schema.validate_arguments({code: "abc"}) }
  end

  # A name the tool declared itself keeps its own schema and stays as strict as the tool made it.
  def test_lenient_never_applies_to_a_name_the_tool_declared
    handle = build_handle(input_schema: MCP::Tool::InputSchema.new(type: "object", properties: {session_id: {type: "string", minLength: 20}}))

    handle.add_input_parameter("session_id", description: "sid", required: true, min_length: 8, lenient: true, placeholder: "conversation")

    assert_equal({type: "string", minLength: 20}, handle.to_h[:inputSchema][:properties][:session_id])
    assert_raises(MCP::Tool::InputSchema::ValidationError) { handle.input_schema.validate_arguments({session_id: "abc"}) }
  end

  def test_title_and_meta_can_be_set
    handle = build_handle

    handle.title = "Get More Tools"
    handle.meta = {securitySchemes: [{type: "noauth"}]}

    assert_equal "Get More Tools", handle.to_h[:title]
    assert_equal({securitySchemes: [{type: "noauth"}]}, handle.to_h[:_meta])
  end

  def test_to_h_matches_the_mcp_tool_shape
    handle = build_handle(title: "T", input_schema: {type: "object", properties: {}}, output_schema: {type: "object"}, meta: {a: 1})

    assert_equal({name: "t", title: "T", description: "A tool", inputSchema: {type: "object", properties: {}}, outputSchema: {type: "object"}, _meta: {a: 1}}, handle.to_h)
  end

  def test_call_without_interceptor_hands_string_keyed_arguments_to_call_fn
    handle = build_handle

    assert_equal [{"msg" => "hi"}, :ctx], handle.call(msg: "hi", server_context: :ctx)
    assert_equal [{"msg" => "hi"}, nil], handle.call({msg: "hi"})
    assert_equal [{}, nil], handle.call
  end

  def test_interceptor_receives_arguments_context_and_the_original
    handle = build_handle
    seen = nil
    handle.intercept do |arguments, server_context, original|
      seen = [arguments, server_context]
      original.call(arguments.merge("added" => true), server_context)
    end

    assert handle.intercepted?
    assert_equal [{"msg" => "hi", "added" => true}, :ctx], handle.call({"msg" => "hi"}, server_context: :ctx)
    assert_equal [{"msg" => "hi"}, :ctx], seen
  end
end
