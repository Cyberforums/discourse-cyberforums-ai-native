# frozen_string_literal: true

# Standalone unit test suite (Minitest) for discourse-cyberforums-ai-native.
# Verifies catalog mapping, security filters, noise rejection, authorization
# boundaries, and tool output contracts locally without requiring a full Rails boot.

require "minitest/autorun"
require "json"
require "time"

# Minimal ActiveSupport shims for standalone execution
class Object
  def presence
    return nil if nil? || (respond_to?(:empty?) && empty?)
    self
  end

  def try(method_name, *args)
    respond_to?(method_name) ? public_send(method_name, *args) : nil
  end
end

class Integer
  def days
    self * 86_400
  end

  def ago
    Time.now.utc - self
  end
end

# Minimal Discourse & DiscourseMcp stubs mirroring 2026.11.0 contracts
module Discourse
  def self.base_url
    "https://meta.cyberforums.com"
  end
end

module I18n
  TRANSLATIONS = {
    "cyberforums_ai_native.errors.category_not_found" => "Category not found",
    "cyberforums_ai_native.errors.solved_plugin_disabled" => "Solved disabled",
    "cyberforums_ai_native.errors.doc_candidates_forbidden" => "Forbidden",
    "cyberforums_ai_native.errors.invalid_query" => "Invalid query",
  }.freeze

  def self.t(key)
    TRANSLATIONS.fetch(key.to_s, key.to_s)
  end
end

module SiteSetting
  class << self
    attr_accessor :cyberforums_ai_native_enabled,
                  :cyberforums_ai_native_noindex_tag,
                  :cyberforums_ai_native_doc_candidate_tag,
                  :cyberforums_ai_native_doc_synced_tag,
                  :cyberforums_ai_native_doc_candidates_allowed_groups,
                  :cyberforums_ai_native_cocobook_mcp_url,
                  :cyberforums_ai_native_cocobook_docs_base_url,
                  :cyberforums_ai_native_catalog_json,
                  :cyberforums_ai_native_search_noise_patterns,
                  :solved_enabled
  end

  self.cyberforums_ai_native_enabled = true
  self.cyberforums_ai_native_noindex_tag = "ai-noindex"
  self.cyberforums_ai_native_doc_candidate_tag = "ai-doc-candidate"
  self.cyberforums_ai_native_doc_synced_tag = "ai-doc-synced"
  self.cyberforums_ai_native_doc_candidates_allowed_groups = "3|48"
  self.cyberforums_ai_native_cocobook_mcp_url = "https://mcp.cocobook.com/v1/docs"
  self.cyberforums_ai_native_cocobook_docs_base_url = "https://docs.cocobook.com"
  self.cyberforums_ai_native_catalog_json = ""
  self.cyberforums_ai_native_search_noise_patterns =
    "^(?:category:\\d+|order:\\w+|in:\\w+|status:\\w+|#\\S+)(?:\\s+(?:category:\\d+|order:\\w+|in:\\w+|status:\\w+|#\\S+))*$|^\\s*$"
  self.solved_enabled = true
end

module DiscourseMcp
  class ToolError < StandardError; end

  module Scopes
    CONTENT_READ = "mcp:content:read"
  end

  module OutputSchema
    STRING = { type: "string" }.freeze
    INTEGER = { type: "integer" }.freeze
    BOOLEAN = { type: "boolean" }.freeze
    STRING_OR_NULL = { type: %w[string null] }.freeze
    INTEGER_OR_NULL = { type: %w[integer null] }.freeze
    STRING_ARRAY = { type: "array", items: STRING }.freeze

    module_function

    def object(optional: [], **properties)
      {
        type: "object",
        properties: properties,
        required: properties.keys.map(&:to_s) - optional,
        additionalProperties: false,
      }
    end
  end

  module ToolHelpers
    module_function

    def text_and_structured(payload)
      {
        content: [{ type: "text", text: JSON.generate(payload) }],
        structuredContent: payload,
      }
    end
  end
end

module DiscourseCyberforumsAiNative
  PLUGIN_NAME = "discourse-cyberforums-ai-native"
  DOC_CANDIDATES_SCOPE = "mcp:cyberforums:doc-candidates:read"
end

module DiscourseSolved
  class SolvedTopic; end
end

require_relative "../lib/discourse_cyberforums_ai_native/catalog_config"
require_relative "../lib/discourse_cyberforums_ai_native/mcp_tools"

FakeUser = Struct.new(:id, :username, :group_ids) do
  def in_any_groups?(ids)
    (Array(group_ids) & Array(ids)).any?
  end
end

FakeGuardian = Struct.new(:user, :staff_flag) do
  def is_staff?
    !!staff_flag
  end
end

FakeCategory = Struct.new(:id, :name, :slug, :parent_category_id, :description_text, :topic_count, :read_restricted)

class McpToolsUnitTest < Minitest::Test
  def setup
    SiteSetting.cyberforums_ai_native_catalog_json = ""
    SiteSetting.cyberforums_ai_native_doc_candidates_allowed_groups = "3|48"
    SiteSetting.cyberforums_ai_native_cocobook_docs_base_url = "https://docs.cocobook.com"
    SiteSetting.solved_enabled = true
  end

  def test_catalog_config_returns_default_metadata_and_book_urls
    cat = FakeCategory.new(6, "MotuCloud", "motucloud", nil, "desc", 3, false)
    meta = DiscourseCyberforumsAiNative::CatalogConfig.metadata_for(cat)

    assert_equal "创作与视觉资产", meta[:group_box]
    assert_equal "running", meta[:stage]
    assert_equal "https://motucloud.com", meta[:official_url]
    assert_equal %w[motucloud motuicons], meta[:cocobook_books].map { |b| b[:slug] }
    assert_equal "https://docs.cocobook.com/books/motucloud/SKILL.md", meta[:cocobook_books].first[:skill_url]
  end

  def test_catalog_config_supports_json_override_and_survives_invalid_json
    cat = FakeCategory.new(6, "MotuCloud", "motucloud", nil, "desc", 3, false)

    SiteSetting.cyberforums_ai_native_catalog_json = JSON.generate(
      "6" => { "group_box" => "覆盖区", "cocobook_books" => ["custom-book"] },
    )
    meta = DiscourseCyberforumsAiNative::CatalogConfig.metadata_for(cat)
    assert_equal "覆盖区", meta[:group_box]
    assert_equal ["custom-book"], meta[:cocobook_books].map { |b| b[:slug] }

    SiteSetting.cyberforums_ai_native_catalog_json = "{not valid json"
    fallback = DiscourseCyberforumsAiNative::CatalogConfig.metadata_for(cat)
    assert_equal "创作与视觉资产", fallback[:group_box]
  end

  def test_noise_search_term_filters_wptea_bot_and_empty_terms
    support = DiscourseCyberforumsAiNative::McpTools::Support

    assert support.noise_search_term?("category:62 order:latest")
    assert support.noise_search_term?("status:solved")
    assert support.noise_search_term?("#wordpress order:views")
    assert support.noise_search_term?("   ")
    assert support.noise_search_term?("a")

    refute support.noise_search_term?("deerlogin oidc pkce")
    refute support.noise_search_term?("WindFonts 离线字体")
    refute support.noise_search_term?("adminCDN 403")
  end

  def test_doc_candidates_access_control_enforces_staff_or_allowed_group
    support = DiscourseCyberforumsAiNative::McpTools::Support

    staff_g = FakeGuardian.new(FakeUser.new(1, "admin", [1, 3]), true)
    assert support.ensure_doc_candidates_access!(staff_g)

    mcp_agent_g = FakeGuardian.new(FakeUser.new(2, "mcp_bot", [48]), false)
    assert support.ensure_doc_candidates_access!(mcp_agent_g)

    regular_g = FakeGuardian.new(FakeUser.new(3, "alice", [10]), false)
    assert_raises(DiscourseMcp::ToolError) do
      support.ensure_doc_candidates_access!(regular_g)
    end
  end

  def test_category_url_handles_empty_slug_and_nested_slug
    support = DiscourseCyberforumsAiNative::McpTools::Support

    top = FakeCategory.new(6, "MotuCloud", "motucloud", nil, "", 3, false)
    assert_equal "https://meta.cyberforums.com/c/motucloud/6", support.category_url(top)

    sub_named = FakeCategory.new(57, "Motuicons 意见", "motuicons-feedback", 6, "", 1, false)
    assert_equal(
      "https://meta.cyberforums.com/c/motucloud/motuicons-feedback/57",
      support.category_url(sub_named, parent_slug: "motucloud"),
    )

    sub_empty = FakeCategory.new(45, "主题开发", "", 15, "", 4, false)
    assert_equal "https://meta.cyberforums.com/c/45", support.category_url(sub_empty, parent_slug: "wordpress")
  end

  def test_excerpt_text_collapses_whitespace_and_truncates_cleanly
    support = DiscourseCyberforumsAiNative::McpTools::Support
    raw = "第一行   测试\r\n\r\n\r\n第二行内容" + ("很长" * 100)
    out = support.excerpt_text(raw, max_chars: 30)

    assert out.length <= 30
    assert out.end_with?("…")
    refute_includes out, "\r"
    refute_includes out, "\n\n\n"
  end

  def test_output_schemas_and_scopes_match_mcp_contract
    assert_equal [DiscourseMcp::Scopes::CONTENT_READ],
                 DiscourseCyberforumsAiNative::McpTools::Catalog::REQUIRED_SCOPES
    assert_equal [DiscourseMcp::Scopes::CONTENT_READ],
                 DiscourseCyberforumsAiNative::McpTools::SolvedSearch::REQUIRED_SCOPES
    assert_equal [DiscourseCyberforumsAiNative::DOC_CANDIDATES_SCOPE],
                 DiscourseCyberforumsAiNative::McpTools::DocCandidates::REQUIRED_SCOPES

    [
      DiscourseCyberforumsAiNative::McpTools::Catalog::OUTPUT_SCHEMA,
      DiscourseCyberforumsAiNative::McpTools::SolvedSearch::OUTPUT_SCHEMA,
      DiscourseCyberforumsAiNative::McpTools::DocCandidates::OUTPUT_SCHEMA,
    ].each do |schema|
      assert_equal "object", schema[:type]
      assert_equal false, schema[:additionalProperties]
      assert schema[:required].is_a?(Array) && !schema[:required].empty?
    end
  end
end
