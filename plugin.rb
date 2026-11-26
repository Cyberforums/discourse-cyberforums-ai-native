# frozen_string_literal: true

# name: discourse-cyberforums-ai-native
# about: Native Discourse MCP read-only composite tools for Cyberforums (catalog, solved search, doc candidates).
# meta_topic_id:
# version: 0.1.0
# authors: WenPai / Cyberforums Engineering
# url: https://feicode.com/Cyberforums/discourse-cyberforums-ai-native
# required_version: 2026.11.0

enabled_site_setting :cyberforums_ai_native_enabled

module ::DiscourseCyberforumsAiNative
  PLUGIN_NAME = "discourse-cyberforums-ai-native"
  DOC_CANDIDATES_SCOPE = "mcp:cyberforums:doc-candidates:read"
end

after_initialize do
  require_relative "lib/discourse_cyberforums_ai_native/catalog_config"
  require_relative "lib/discourse_cyberforums_ai_native/mcp_tools"

  register_mcp_tool(
    "cyberforums_catalog",
    title: "Cyberforums product catalog",
    description:
      "Lists public Cyberforums product categories with solved topic counts, official ecosystem URLs, and CocoBook Docs book mappings.",
    implementation: DiscourseCyberforumsAiNative::McpTools::Catalog,
    input_schema: {
      type: "object",
      properties: {
        parent_slug: {
          type: "string",
          maxLength: 100,
          description: "Optional parent category slug to filter subcategories.",
        },
        include_subcategories: {
          type: "boolean",
          default: true,
          description: "Include public subcategories in the returned catalog.",
        },
        include_empty: {
          type: "boolean",
          default: true,
          description: "Include incubating/empty categories with zero topics.",
        },
      },
      additionalProperties: false,
    },
    output_schema: DiscourseCyberforumsAiNative::McpTools::Catalog::OUTPUT_SCHEMA,
    required_scopes: DiscourseCyberforumsAiNative::McpTools::Catalog::REQUIRED_SCOPES,
    annotations: {
      readOnlyHint: true,
      destructiveHint: false,
      idempotentHint: true,
      openWorldHint: false,
    },
    risk: :read,
    availability: -> { SiteSetting.cyberforums_ai_native_enabled },
  )

  register_mcp_tool(
    "cyberforums_solved_search",
    title: "Search Cyberforums solved Q&A",
    description:
      "Searches public, non-noindex Cyberforums topics that have an accepted Solved answer and returns verified question/answer excerpts with canonical links.",
    implementation: DiscourseCyberforumsAiNative::McpTools::SolvedSearch,
    input_schema: {
      type: "object",
      properties: {
        query: {
          type: "string",
          minLength: 1,
          maxLength: 200,
          description: "Search keywords (Chinese or English).",
        },
        category_slug: {
          type: "string",
          maxLength: 100,
          description: "Optional public category slug to scope the search.",
        },
        limit: {
          type: "integer",
          minimum: 1,
          maximum: 20,
          default: 10,
          description: "Maximum number of solved topics to return (1-20).",
        },
        max_excerpt_chars: {
          type: "integer",
          minimum: 100,
          maximum: 2000,
          default: 600,
          description: "Maximum characters for question and accepted answer excerpts.",
        },
      },
      required: ["query"],
      additionalProperties: false,
    },
    output_schema: DiscourseCyberforumsAiNative::McpTools::SolvedSearch::OUTPUT_SCHEMA,
    required_scopes: DiscourseCyberforumsAiNative::McpTools::SolvedSearch::REQUIRED_SCOPES,
    annotations: {
      readOnlyHint: true,
      destructiveHint: false,
      idempotentHint: true,
      openWorldHint: false,
    },
    risk: :read,
    availability: -> do
      SiteSetting.cyberforums_ai_native_enabled &&
        defined?(DiscourseSolved::SolvedTopic) &&
        SiteSetting.try(:solved_enabled)
    end,
  )

  register_mcp_tool(
    "cyberforums_doc_candidates",
    title: "Cyberforums CocoBook doc candidates",
    description:
      "Staff/authorized-group only: lists high-value public Solved topics ready to feed back into CocoBook Docs and human zero-hit search queries with bot noise removed.",
    implementation: DiscourseCyberforumsAiNative::McpTools::DocCandidates,
    input_schema: {
      type: "object",
      properties: {
        days: {
          type: "integer",
          minimum: 1,
          maximum: 365,
          default: 30,
          description: "Lookback window in days (1-365).",
        },
        solved_limit: {
          type: "integer",
          minimum: 1,
          maximum: 50,
          default: 15,
          description: "Maximum solved doc candidates to return.",
        },
        zero_hit_limit: {
          type: "integer",
          minimum: 1,
          maximum: 50,
          default: 20,
          description: "Maximum zero-hit search terms to return.",
        },
        min_zero_hit_count: {
          type: "integer",
          minimum: 1,
          maximum: 100,
          default: 2,
          description: "Minimum occurrences for a zero-hit query to be reported.",
        },
      },
      additionalProperties: false,
    },
    output_schema: DiscourseCyberforumsAiNative::McpTools::DocCandidates::OUTPUT_SCHEMA,
    required_scopes: DiscourseCyberforumsAiNative::McpTools::DocCandidates::REQUIRED_SCOPES,
    annotations: {
      readOnlyHint: true,
      destructiveHint: false,
      idempotentHint: true,
      openWorldHint: false,
    },
    risk: :read,
    availability: -> { SiteSetting.cyberforums_ai_native_enabled },
  )
end
