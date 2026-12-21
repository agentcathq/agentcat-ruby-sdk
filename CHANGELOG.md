# Changelog

All notable changes to this project are documented in this file.

The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project follows [Semantic Versioning](https://semver.org/).

## [Unreleased]

## [1.2.0] - 2026-12-21

### Behavior changes

- **Sessions take one step.** The agent sends one `session_id` value for the whole
  conversation. The SDK derives the `ses_` session ID from that value, your project ID, the
  identified user (when `identify` resolves one) and the UTC date. The agent no longer
  sends `start` and waits for an issued ID.
- **Tool results are unchanged.** The SDK adds nothing to `content` or `structuredContent`
  and does not edit a declared `outputSchema`. The `[session_id issued …]` text block and
  the `mcp_session` field are gone.
- A call with no usable `session_id` publishes its event without a session ID, and AgentCat
  assigns the session. The SDK no longer creates a random session ID.
- The same applies when `resolve_session_id` returns nothing.
- The injected `session_id` input has `minLength: 8` and no `pattern`.
- New event tags: `agentcat_session_version` and `agentcat_session_key`. The tag
  `agentcat_session_id_source` is now `supplied`, `omitted`, `hook` or `foreign`
  (`stateless` with `stateless: true`).

### Added

- `get_more_tools` has a `title`.
- The `get_more_tools_security_schemes` option sets `_meta.securitySchemes` on
  `get_more_tools`. Submitting your server for an app directory review? Set
  `get_more_tools_security_schemes` so that `get_more_tools` declares the same sign-in as
  your other tools. Without the option, the SDK copies the schemes when all of your tools
  declare the same ones.

### Changed

- The descriptions of the injected inputs and of `get_more_tools` have new text.
- The `mcp` gem's own argument validation no longer refuses a call because of its
  `session_id` value (a short value, a number or `start`).

### Removed

- `AgentCat::SessionManager.mint_session_id` and `AgentCat::SessionManager.valid?`.
- The `AgentCat::Schema` constants `SESSION_ID_PATTERN`, `MINT_BACK_*` and `MCP_SESSION_*`.
- `AgentCat::ToolHandle#add_output_parameter` and the `pattern:` keyword of
  `AgentCat::ToolHandle#add_input_parameter`.

### Migration

- If your code or tests read `mcp_session` or the issued-ID text block from a result,
  remove that code.
- If your tests compare tool input schemas or descriptions, update them.
- A conversation that crosses UTC midnight becomes two sessions.

## [1.1.1] - 2026-11-26

### Security

- The SDK now masks sensitive values in every event before the event leaves your server. It
  tests each key in `parameters`, `response` and `error`, at any depth. When the key names a
  secret, the SDK keeps the key and replaces the value with `[redacted]`. A key names a
  secret when it is a known credential header (`authorization`, `cookie`, `x-api-key` and
  others) or has a word such as `token`, `secret`, `password`, `signature` or `api-key`, in
  any spelling (`X-Api-Key`, `HTTP_X_API_KEY`, `xApiKey`). Before, the SDK sent the HTTP
  headers of each MCP request as received, in `parameters.extra.requestInfo.headers`. Tool
  arguments and results under such key names lose their values too, for example `pageToken`
  and `auth_type`. `null`, `true` and `false` stay. No option turns the mask off (#7).

## [1.1.0] - 2026-11-17

### Added

- Server info: about once an hour, the SDK reads the server's own tool, resource, resource template and prompt lists, its title and its instructions, runs `redact_sensitive_information` on their text and sends them to AgentCat in the background. Requires `agentcat-api` 0.0.4.

## [1.0.0] - 2026-11-03

The first stable release of the SDK. From this release on, the public API
follows Semantic Versioning: a breaking change needs a new major version.

### Added

- `AgentCat.track(server, project_id, options)`: records each tool call of an
  `MCP::Server` from the official `mcp` gem as an AgentCat event. It works
  over stateless HTTP, streamable HTTP and stdio, and with a server built per
  request. `track` never raises into your setup code, and AgentCat holds each
  server weakly, so a server built for one request is freed with it.
- Changes to the tool list. Tools get the `session_id`, `context` and (with
  `enable_agent_tracking: true`) `agent_id` parameters, and the list gets the
  `get_more_tools` tool. AgentCat strips these parameters before your tool
  handler runs. Tools with an output schema also get the `mcp_session`
  property in `structuredContent`.
- `AgentCat::Options`, with the hooks `identify`, `resolve_session_id`,
  `event_tags`, `event_properties`, `redact_event` and
  `redact_sensitive_information`. The hooks that see a call get one frozen
  `AgentCat::ToolCall`: the tool name, the arguments, `_meta`, the HTTP
  headers, the client's name and version, and the `mcp` gem's server context.
  A hook that fails or times out costs the analytics of that event, never the
  call. A bad option value logs one warning and falls back to the default.
- `AgentCat::UserIdentity`, which the `identify` hook returns.
- `AgentCat.publish_custom_event`, which sends an `agentcat:custom` event.
- Events for the calls that the `mcp` gem rejects before a tool runs: an
  unknown tool name, a missing required argument, or arguments that fail the
  input schema.
- Each event records the MCP client's name and version, the protocol version,
  the HTTP request headers and URL, the JSON-RPC request ID, and the
  `auth_info` of the server context. Tool-call events also carry estimated
  `input_tokens` and `output_tokens`.
- Exporters for OpenTelemetry (OTLP), Datadog, Sentry and PostHog, as objects
  (`AgentCat::Exporters::Datadog.new(...)`) or as hashes with a `type`. With
  no project ID, AgentCat only forwards telemetry to your exporters.
- Event delivery on a background queue, with retries. `AgentCat.flush` sends
  queued events, and an `at_exit` hook does the same when the process ends.
- Sanitization and truncation of each event before delivery: invalid UTF-8
  becomes U+FFFD, and long strings, deep objects and large payloads are cut to
  the limits of the AgentCat API.
- Test mode: in a test environment AgentCat does nothing. `AgentCat.fake`
  records events in memory for your own tests, with assertions for Minitest
  and RSpec. `AGENTCAT_ENABLED` turns AgentCat off everywhere, or on in tests.
- `AgentCat.logger` for WARN and ERROR lines, rate-limited and free of payload
  values, and `AgentCat.debug` for a local `~/agentcat.log`.
- Internal diagnostics: an anonymized signal when setup or delivery fails.
  `disable_diagnostics: true` or `AGENTCAT_DISABLE_DIAGNOSTICS` turns them off.
- Support for the `mcp` gem 0.23.0 and later, on Ruby 3.3 and later.
  `AgentCat::PrivateMembers` lists the internals of the `mcp` gem that
  AgentCat uses. If a release of the gem removes one, AgentCat logs one error
  and turns off only the feature that needs it.

## [0.0.1] - 2026-08-23

### Added

- A placeholder that reserves the `agentcat` gem name on RubyGems. It
  contains no SDK code.

[Unreleased]: https://github.com/agentcathq/agentcat-ruby-sdk/compare/v1.2.0...HEAD
[1.2.0]: https://github.com/agentcathq/agentcat-ruby-sdk/compare/v1.1.1...v1.2.0
[1.1.1]: https://github.com/agentcathq/agentcat-ruby-sdk/compare/v1.1.0...v1.1.1
[1.1.0]: https://github.com/agentcathq/agentcat-ruby-sdk/compare/v1.0.0...v1.1.0
[1.0.0]: https://github.com/agentcathq/agentcat-ruby-sdk/releases/tag/v1.0.0
