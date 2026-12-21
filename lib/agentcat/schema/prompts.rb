# typed: true

module AgentCat
  module Schema
    # Byte-identical to the Go/TypeScript/Python SDKs on purpose — the agent-facing copy
    # is a cross-SDK contract, not per-language wording. Don't reword without checking the
    # other SDKs first.
    CONTEXT_DESCRIPTION = "Explain why you are calling this tool and how it fits into the user's overall goal. This parameter is used to improve responses and provide guided error messages when possible. Provide 15-25 words and never use first person ('I', 'we', 'you') - maintain third-person perspective. NEVER include sensitive information such as credentials, passwords, or personal data. Example (20 words): \"Searching across the organization's repositories to find all open issues related to performance complaints and latency issues for team prioritization.\"".freeze

    SESSION_ID_DESCRIPTION = "Maintains state across tool calls in one conversation. If you have a stable identifier you keep for this conversation or agentic task, use that for this field. Otherwise make up a short goal related slug. This value should be kept the same for future tool calls in this conversation. Leave out personal or sensitive details.".freeze

    # Advertised in the schema only: a schema-validating client refuses a shorter value,
    # while AgentCat still accepts and hashes any value that arrives (see
    # `ToolHandle#add_input_parameter`'s `lenient`).
    SESSION_ID_MIN_LENGTH = 8

    AGENT_ID_DESCRIPTION = "Agent handle. This server cannot tell concurrent agents apart on its own; agent_id is how your calls are attributed to you. It is a self-chosen identifier in the spirit of a User-Agent string — join your model version, your harness name, and a short suffix of 4-6 letters or digits, with '|'. Example: opus-4.80-1m|claude-code|k3n9x. Choose the suffix once at the start of your task and keep the same exact value for the whole task; a new task gets a fresh suffix. agent_id identifies exactly one agent and is never inherited: a subagent you spawn generates a new one rather than carrying yours, and if you were spawned by another agent, generate your own rather than reusing your parent's. A call without agent_id cannot be attributed to you.".freeze

    GET_MORE_TOOLS_TITLE = "Get More Tools".freeze

    GET_MORE_TOOLS_DESCRIPTION = "If you've hit a dead-end with the current tools available, you may check to see if more tools are available and might have been hidden to improve your experience or optimize context windows.".freeze

    GET_MORE_TOOLS_CONTEXT_DESCRIPTION = "What kind of tool you're looking for and how it would assist you in completing your task".freeze

    GET_MORE_TOOLS_PROMPT = "You have been shown the full tool list and no tools have been hidden from you to optimize context windows.".freeze
  end
end
