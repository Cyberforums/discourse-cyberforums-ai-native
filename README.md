# discourse-cyberforums-ai-native

Discourse `2026.11.0+` native MCP extension and CocoBook Docs knowledge-flywheel plugin for **Cyberforums (`meta.cyberforums.com`)** (`v0.2.0`).

## Features

### 1. Five Read-Only Composite MCP Tools

Registered via Discourse's official `register_mcp_tool` / `DiscourseMcp::Registry` API (zero core monkey-patching; inherits Discourse's native OAuth 2.1, `Guardian` visibility enforcement, rate limiting, and 90-day `McpAuditLog`):

1. **`cyberforums_catalog`** (`mcp:content:read`): Lists public product categories with solved topic counts, official ecosystem URLs, and CocoBook Docs (`docs.cocobook.com`) book mappings.
2. **`cyberforums_solved_search`** (`mcp:content:read`): Searches public, non-`ai-noindex` topics that have an accepted `Solved` answer, returning verified question/answer excerpts and canonical URLs.
3. **`cyberforums_doc_candidates`** (`mcp:cyberforums:doc-candidates:read`, staff / permitted group only): Returns high-value public `Solved` topics ready for CocoBook Docs feedback and human zero-hit search terms with crawler/automated filter noise removed.
4. **`cyberforums_top_voted_requests`** (`mcp:content:read`, staff / permitted group only): Ranks public, non-`ai-noindex` feature request topics by `discourse_voting_topic_vote_count` (safely falling back to `like_count` with `vote_source: "likes_fallback"` if topic voting is unavailable), excluding `status-resolved` by default.
5. **`cyberforums_bug_pulse`** (`mcp:content:read`, staff / permitted group only): Summarizes public, non-`ai-noindex` `bug`-tagged topics by category (`total_bugs`, `resolved_bugs`, `open_bugs`, `unanswered_over_threshold`), lists the oldest unanswered bugs exceeding `unanswered_hours`, and reports Top 10 co-occurring tags.

### 2. Staff One-Click Push to CocoBook Docs Human Review Queue

On eligible public `Solved` topics (non-private, non-`ai-noindex`, non-`ai-doc-synced`), staff users see a **推送到酷可文档审核队列** action button above the topic footer:

- `GET /cyberforums-ai-native/topics/:topic_id/doc-proposal-preview.json` (staff-only): Validates topic eligibility, deterministically redacts emails (`[redacted-email]`), mainland China mobile numbers (`[redacted-phone]`), IPv4 addresses (`[redacted-ip]`), and common secrets/tokens (`[redacted-secret]`), strips Emoji, and generates a 7-section CocoBook troubleshooting Markdown draft.
- `POST /cyberforums-ai-native/topics/:topic_id/doc-proposal.json` (staff-only): Re-validates eligibility and runs a second-pass redaction defense before calling `https://mcp.cocobook.com/v1/docs/agent` (`docs_agent_submit_proposal`) with **hardcoded `auto_apply: false`**. On success, tags the topic with `ai-doc-candidate` and stores `topic.custom_fields["cocobook_proposal_id"]`.
- When `cyberforums_ai_native_cocobook_pat` is not configured, the UI displays a clear notice and offers a **复制脱敏草稿** button instead of failing.

## Security Guarantees

- Strictly queries `Topic.listable_topics.secured(guardian).where(archetype: Archetype.default)` and `Category.secured(guardian).where(read_restricted: false)` while hard-excluding private/template category IDs (`3`, `23`, `56`, `64`).
- Never exposes private categories (`Manager`, `VM 协作`, `神兽`), template category (`#64`), personal messages (PMs), deleted/hidden posts, or topics tagged `ai-noindex`.
- Enforces HTTPS-only and configured-host matching for CocoBook Agent requests with a 15-second timeout and hardcoded `auto_apply: false`.
- `cyberforums_ai_native_cocobook_pat` is stored as a `secret: true` site setting and redacted from any upstream error message.

## Testing

### Inside Discourse RSpec environment

```bash
bundle exec rspec plugins/discourse-cyberforums-ai-native/spec
```

### Standalone Local Ruby Unit & Syntax Checks

```bash
find . -name '*.rb' -exec ruby -c {} +
ruby test/mcp_tools_unit_test.rb
ruby test/v02_unit_test.rb
```
