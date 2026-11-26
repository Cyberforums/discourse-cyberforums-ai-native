# frozen_string_literal: true

# name: discourse-cyberforums-ai-native
# about: Native Discourse MCP read-only composite tools (catalog, solved search, doc candidates, top voted requests, bug pulse) and staff CocoBook Docs proposal workflow for Cyberforums.
# meta_topic_id:
# version: 0.2.0
# authors: WenPai / Cyberforums Engineering
# url: https://feicode.com/Cyberforums/discourse-cyberforums-ai-native
# required_version: 2026.11.0

enabled_site_setting :cyberforums_ai_native_enabled

module ::DiscourseCyberforumsAiNative
  PLUGIN_NAME = "discourse-cyberforums-ai-native"
  DOC_CANDIDATES_SCOPE = "mcp:cyberforums:doc-candidates:read"
end

require_relative "lib/discourse_cyberforums_ai_native/engine"

# Must remain top-level (outside after_initialize) so Discourse compiles and ships the stylesheet.
register_asset "stylesheets/ai-native-doc-proposal.scss"

after_initialize do
  require_relative "lib/discourse_cyberforums_ai_native/catalog_config"
  require_relative "lib/discourse_cyberforums_ai_native/redactor"
  require_relative "lib/discourse_cyberforums_ai_native/proposal_builder"
  require_relative "lib/discourse_cyberforums_ai_native/cocobook_client"
  require_relative "lib/discourse_cyberforums_ai_native/mcp_tools"
  require_relative "app/controllers/discourse_cyberforums_ai_native/doc_proposals_controller"

  register_topic_custom_field_type("cocobook_proposal_id", :string)

  add_to_serializer(
    :topic_view,
    :cocobook_proposal_id,
    include_condition: -> { scope.is_staff? },
  ) { object.topic.custom_fields["cocobook_proposal_id"] }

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

  register_mcp_tool(
    "cyberforums_top_voted_requests",
    title: "Cyberforums top voted feature requests",
    description:
      "Staff/authorized-group only: ranks public, non-noindex Cyberforums feature request topics by topic voting count (with safe like_count fallback) and excludes status-resolved by default.",
    implementation: DiscourseCyberforumsAiNative::McpTools::TopVotedRequests,
    input_schema: {
      type: "object",
      properties: {
        category_slug: {
          type: "string",
          maxLength: 100,
          description: "Optional public category slug to scope the requests.",
        },
        days: {
          type: "integer",
          minimum: 1,
          maximum: 365,
          default: 90,
          description: "Lookback window in days (1-365).",
        },
        limit: {
          type: "integer",
          minimum: 1,
          maximum: 30,
          default: 15,
          description: "Maximum number of topics to return (1-30).",
        },
        include_resolved: {
          type: "boolean",
          default: false,
          description: "Include topics tagged status-resolved.",
        },
      },
      additionalProperties: false,
    },
    output_schema: DiscourseCyberforumsAiNative::McpTools::TopVotedRequests::OUTPUT_SCHEMA,
    required_scopes: DiscourseCyberforumsAiNative::McpTools::TopVotedRequests::REQUIRED_SCOPES,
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
    "cyberforums_bug_pulse",
    title: "Cyberforums public bug pulse",
    description:
      "Staff/authorized-group only: summarizes public, non-noindex bug-tagged topics by category, lists oldest unanswered bugs exceeding the hour threshold, and reports top co-occurring tags.",
    implementation: DiscourseCyberforumsAiNative::McpTools::BugPulse,
    input_schema: {
      type: "object",
      properties: {
        category_slug: {
          type: "string",
          maxLength: 100,
          description: "Optional public category slug to scope the bug report.",
        },
        days: {
          type: "integer",
          minimum: 1,
          maximum: 90,
          default: 30,
          description: "Lookback window in days (1-90).",
        },
        unanswered_hours: {
          type: "integer",
          minimum: 1,
          maximum: 168,
          default: 12,
          description: "Minimum hours without a human reply to flag as unanswered (1-168).",
        },
        limit: {
          type: "integer",
          minimum: 1,
          maximum: 30,
          default: 15,
          description: "Maximum oldest unanswered bug topics to list (1-30).",
        },
      },
      additionalProperties: false,
    },
    output_schema: DiscourseCyberforumsAiNative::McpTools::BugPulse::OUTPUT_SCHEMA,
    required_scopes: DiscourseCyberforumsAiNative::McpTools::BugPulse::REQUIRED_SCOPES,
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
