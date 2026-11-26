# discourse-cyberforums-ai-native

Discourse `2026.11.0+` native MCP extension plugin for **Cyberforums (`meta.cyberforums.com`)**.

Registers 3 read-only composite MCP tools via Discourse's official `register_mcp_tool` / `DiscourseMcp::Registry` API (zero core monkey-patching; inherits Discourse's native OAuth 2.1, `Guardian` visibility enforcement, rate limiting, and 90-day `McpAuditLog`):

1. **`cyberforums_catalog`** (`mcp:content:read`): Lists public product categories with solved topic counts, official ecosystem URLs, and CocoBook Docs (`docs.cocobook.com`) book mappings.
2. **`cyberforums_solved_search`** (`mcp:content:read`): Searches public, non-`ai-noindex` topics that have an accepted `Solved` answer, returning verified question/answer excerpts and canonical URLs.
3. **`cyberforums_doc_candidates`** (`mcp:cyberforums:doc-candidates:read`, staff / permitted group only): Returns high-value public `Solved` topics ready for CocoBook Docs feedback and human zero-hit search terms with crawler/automated filter noise removed.

## Security Guarantees

- Strictly queries `Topic.listable_topics.secured(guardian).where(archetype: Archetype.default)` and `Category.secured(guardian).where(read_restricted: false)`.
- Never exposes private categories (`Manager`, `VM 协作`, `神兽`), personal messages (PMs), deleted/hidden posts, or topics tagged `ai-noindex`.
- `cyberforums_doc_candidates` enforces both a dedicated OAuth scope (`mcp:cyberforums:doc-candidates:read`) and runtime `Guardian` / group-membership validation.

## Testing

### Inside Discourse RSpec environment

```bash
bundle exec rspec plugins/discourse-cyberforums-ai-native/spec
```

### Standalone Local Ruby Unit & Syntax Checks

```bash
find . -name '*.rb' -exec ruby -c {} +
ruby test/mcp_tools_unit_test.rb
```
