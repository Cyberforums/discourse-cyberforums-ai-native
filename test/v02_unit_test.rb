# frozen_string_literal: true

# Standalone unit test suite (Minitest) for discourse-cyberforums-ai-native v0.2.0.
# Covers Tool 4 (TopVotedRequests), Tool 5 (BugPulse), Redactor, ProposalBuilder,
# CocobookClient, and strict public/private data isolation without requiring Rails boot.

require "minitest/autorun"
require "json"
require "time"

unless Object.method_defined?(:presence)
  class Object
    def presence
      return nil if nil? || (respond_to?(:empty?) && empty?)
      self
    end

    def try(method_name, *args)
      respond_to?(method_name) ? public_send(method_name, *args) : nil
    end
  end
end

unless Integer.method_defined?(:days)
  class Integer
    def days
      self * 86_400
    end

    def ago
      Time.now.utc - self
    end
  end
end

unless defined?(Discourse)
  module Discourse
    def self.base_url
      "https://meta.cyberforums.com"
    end
  end
end

unless defined?(Archetype)
  module Archetype
    def self.default
      "regular"
    end
  end
end

unless defined?(I18n)
  module I18n
    TRANSLATIONS = {
      "cyberforums_ai_native.errors.category_not_found" => "Category not found",
      "cyberforums_ai_native.errors.solved_plugin_disabled" => "Solved disabled",
      "cyberforums_ai_native.errors.doc_candidates_forbidden" => "Forbidden",
      "cyberforums_ai_native.errors.invalid_query" => "Invalid query",
    }.freeze

    def self.t(key, **_opts)
      TRANSLATIONS.fetch(key.to_s, key.to_s)
    end
  end
end

unless defined?(SiteSetting)
  module SiteSetting
    class << self
      attr_accessor :cyberforums_ai_native_enabled,
                    :cyberforums_ai_native_cocobook_propose_enabled,
                    :cyberforums_ai_native_cocobook_endpoint,
                    :cyberforums_ai_native_cocobook_pat,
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
  end
end

SiteSetting.cyberforums_ai_native_enabled = true
SiteSetting.cyberforums_ai_native_cocobook_propose_enabled = true
SiteSetting.cyberforums_ai_native_cocobook_endpoint = "https://mcp.cocobook.com/v1/docs/agent"
SiteSetting.cyberforums_ai_native_cocobook_pat = ""
SiteSetting.cyberforums_ai_native_noindex_tag = "ai-noindex"
SiteSetting.cyberforums_ai_native_doc_candidate_tag = "ai-doc-candidate"
SiteSetting.cyberforums_ai_native_doc_synced_tag = "ai-doc-synced"
SiteSetting.cyberforums_ai_native_doc_candidates_allowed_groups = "3|48"
SiteSetting.cyberforums_ai_native_cocobook_mcp_url = "https://mcp.cocobook.com/v1/docs"
SiteSetting.cyberforums_ai_native_cocobook_docs_base_url = "https://docs.cocobook.com"
SiteSetting.cyberforums_ai_native_catalog_json = ""
SiteSetting.cyberforums_ai_native_search_noise_patterns =
  "^(?:category:\\d+|order:\\w+|in:\\w+|status:\\w+|#\\S+)(?:\\s+(?:category:\\d+|order:\\w+|in:\\w+|status:\\w+|#\\S+))*$|^\\s*$"
SiteSetting.solved_enabled = true

unless defined?(DiscourseMcp)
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
end

module DiscourseCyberforumsAiNative
  PLUGIN_NAME = "discourse-cyberforums-ai-native" unless const_defined?(:PLUGIN_NAME)
  DOC_CANDIDATES_SCOPE = "mcp:cyberforums:doc-candidates:read" unless const_defined?(:DOC_CANDIDATES_SCOPE)
end

unless defined?(DiscourseSolved)
  module DiscourseSolved
    class SolvedTopic; end
  end
end

require_relative "../lib/discourse_cyberforums_ai_native/catalog_config"
require_relative "../lib/discourse_cyberforums_ai_native/redactor"
require_relative "../lib/discourse_cyberforums_ai_native/proposal_builder"
require_relative "../lib/discourse_cyberforums_ai_native/cocobook_client"
require_relative "../lib/discourse_cyberforums_ai_native/mcp_tools"

V02Tag = Struct.new(:id, :name)
V02User = Struct.new(:id, :username, :group_ids) do
  def in_any_groups?(ids)
    (Array(group_ids) & Array(ids)).any?
  end
end
V02Guardian = Struct.new(:user, :staff_flag) do
  def is_staff?
    !!staff_flag
  end

  def can_see?(_record)
    true
  end
end
V02Category = Struct.new(:id, :name, :slug, :parent_category_id, :description_text, :topic_count, :read_restricted)
V02Post = Struct.new(:id, :topic_id, :post_number, :raw, :deleted_at, :hidden)
V02Topic = Struct.new(
  :id,
  :title,
  :slug,
  :category_id,
  :category,
  :archetype,
  :visible,
  :deleted_at,
  :tags,
  :user,
  :like_count,
  :views,
  :posts_count,
  :created_at,
  :custom_fields,
  :resolved_vote_count,
) do
  def read_attribute(attr)
    public_send(attr)
  end
end

class V02UnitTest < Minitest::Test
  def setup
    SiteSetting.cyberforums_ai_native_enabled = true
    SiteSetting.cyberforums_ai_native_cocobook_propose_enabled = true
    SiteSetting.cyberforums_ai_native_cocobook_endpoint = "https://mcp.cocobook.com/v1/docs/agent"
    SiteSetting.cyberforums_ai_native_cocobook_pat = ""
    SiteSetting.cyberforums_ai_native_noindex_tag = "ai-noindex"
    SiteSetting.cyberforums_ai_native_doc_candidate_tag = "ai-doc-candidate"
    SiteSetting.cyberforums_ai_native_doc_synced_tag = "ai-doc-synced"
    SiteSetting.cyberforums_ai_native_doc_candidates_allowed_groups = "3|48"
    SiteSetting.cyberforums_ai_native_cocobook_docs_base_url = "https://docs.cocobook.com"
    SiteSetting.cyberforums_ai_native_catalog_json = ""
    SiteSetting.solved_enabled = true
  end

  # --- Redactor tests ---

  def test_redactor_masks_all_four_categories_and_reports_counts
    raw = <<~TEXT
      联系邮箱：alice.dev@example.com，备用 bob@corp.cn
      手机号：13812345678 以及 +86 18600001111
      内网地址 192.168.1.25:8080 和公网 114.114.114.114，但版本号 v1.2.3.4 保留
      凭据：sk-proj_1234567890abcdef cb_pat_testtoken_9988 ghp_1234567890abcdefghij123456 g2a_client_abcdef12
      Authorization: Bearer eyJhbGciOiJIUzI1NiJ9.abcdef123456
      api_key=super_secret_val_99 token="tok_xyz_987654" password=mySecretPass123
    TEXT

    res = DiscourseCyberforumsAiNative::Redactor.redact(raw)

    assert_equal 2, res[:redactions][:email]
    assert_equal 2, res[:redactions][:phone]
    assert_equal 2, res[:redactions][:ip]
    assert_equal 8, res[:redactions][:secret]
    assert_equal 14, res[:total_redactions]

    out = res[:text]
    refute_includes out, "alice.dev@example.com"
    refute_includes out, "bob@corp.cn"
    refute_includes out, "13812345678"
    refute_includes out, "18600001111"
    refute_includes out, "192.168.1.25"
    refute_includes out, "114.114.114.114"
    refute_includes out, "sk-proj_1234567890abcdef"
    refute_includes out, "cb_pat_testtoken_9988"
    refute_includes out, "ghp_1234567890abcdefghij123456"
    refute_includes out, "g2a_client_abcdef12"
    refute_includes out, "eyJhbGciOiJIUzI1NiJ9"
    refute_includes out, "super_secret_val_99"
    refute_includes out, "tok_xyz_987654"
    refute_includes out, "mySecretPass123"

    assert_includes out, "[redacted-email]"
    assert_includes out, "[redacted-phone]"
    assert_includes out, "[redacted-ip]"
    assert_includes out, "[redacted-secret]"
    assert_includes out, "v1.2.3.4"

    # Second-pass idempotency
    second = DiscourseCyberforumsAiNative::Redactor.redact(out)
    assert_equal 0, second[:total_redactions]
    assert_equal out, second[:text]
  end

  # --- ProposalBuilder tests ---

  def test_proposal_builder_generates_seven_section_redacted_emoji_free_markdown
    cat = V02Category.new(6, "MotuCloud", "motucloud", nil, "desc", 5, false)
    user = V02User.new(10, "tester", [])
    topic = V02Topic.new(
      401,
      "🚀 MotuCloud OSS 403 报错排查 alice@example.com",
      "motucloud-oss-403",
      6,
      cat,
      "regular",
      true,
      nil,
      [V02Tag.new(1, "bug"), V02Tag.new(2, "oss")],
      user,
      12,
      180,
      3,
      Time.now.utc - 7200,
      {},
      0,
    )
    q_post = V02Post.new(1001, 401, 1, "🎉 在 10.0.0.8 调用返回 403，联系 13912345678", nil, false)
    a_post = V02Post.new(
      1002,
      401,
      2,
      "✅ 请核对 MOTU_OSS_BUCKET 并清除旧 api_key=my_prod_key_12345 后刷新 CDN 缓存。",
      nil,
      false,
    )

    draft = DiscourseCyberforumsAiNative::ProposalBuilder.build(
      topic,
      question_post: q_post,
      answer_post: a_post,
      pat_configured: false,
    )

    assert_equal true, draft[:eligible]
    assert_equal "ok", draft[:reason]
    assert_equal false, draft[:already_synced]
    assert_equal false, draft[:pat_configured]
    assert_equal "motucloud", draft[:target_book_slug]
    assert_equal "https://meta.cyberforums.com/t/motucloud-oss-403/401", draft[:source_url]

    # Redaction counts across title + question + answer
    assert_equal 1, draft[:redactions][:email]
    assert_equal 1, draft[:redactions][:phone]
    assert_equal 1, draft[:redactions][:ip]
    assert_equal 1, draft[:redactions][:secret]
    assert_equal 4, draft[:redactions][:total]

    # Zero Emoji & preserves English technical terms
    refute_match DiscourseCyberforumsAiNative::ProposalBuilder::EMOJI_REGEX, draft[:title]
    refute_match DiscourseCyberforumsAiNative::ProposalBuilder::EMOJI_REGEX, draft[:markdown]
    assert_includes draft[:markdown], "MOTU_OSS_BUCKET"
    assert_includes draft[:markdown], "CDN"
    refute_includes draft[:markdown], "alice@example.com"
    refute_includes draft[:markdown], "10.0.0.8"
    refute_includes draft[:markdown], "13912345678"
    refute_includes draft[:markdown], "my_prod_key_12345"

    # All 7 required headings present in exact order
    positions =
      DiscourseCyberforumsAiNative::ProposalBuilder::REQUIRED_HEADINGS.map do |heading|
        idx = draft[:markdown].index(heading)
        refute_nil idx, "Missing heading: #{heading}"
        idx
      end
    assert_equal positions.sort, positions

    html = DiscourseCyberforumsAiNative::ProposalBuilder.markdown_to_safe_html(draft[:markdown])
    assert_includes html, "<h2>问题判断</h2>"
    assert_includes html, "<h2>来源与版本</h2>"
    refute_includes html, "<script"
  end

  def test_proposal_builder_rejects_private_excluded_noindex_synced_and_pm_topics
    pub_cat = V02Category.new(6, "MotuCloud", "motucloud", nil, "", 1, false)
    priv_cat = V02Category.new(99, "Private", "priv", nil, "", 1, true)
    user = V02User.new(10, "tester", [])
    ans = V02Post.new(2002, 500, 2, "Answer", nil, false)

    # Excluded hard-coded private/template IDs: 3, 23, 56, 64
    [3, 23, 56, 64].each do |excluded_id|
      cat = V02Category.new(excluded_id, "Internal", "internal-#{excluded_id}", nil, "", 1, false)
      t = V02Topic.new(500, "Secret", "secret", excluded_id, cat, "regular", true, nil, [], user, 0, 0, 2, Time.now.utc, {}, 0)
      res = DiscourseCyberforumsAiNative::ProposalBuilder.build(t, answer_post: ans)
      assert_equal false, res[:eligible], "Category #{excluded_id} must be rejected"
      assert_equal "private_or_excluded_category", res[:reason]
    end

    # read_restricted category
    t_priv = V02Topic.new(501, "Secret", "secret", 99, priv_cat, "regular", true, nil, [], user, 0, 0, 2, Time.now.utc, {}, 0)
    assert_equal "private_or_excluded_category",
                 DiscourseCyberforumsAiNative::ProposalBuilder.build(t_priv, answer_post: ans)[:reason]

    # Personal message
    t_pm = V02Topic.new(502, "PM", "pm", 6, pub_cat, "private_message", true, nil, [], user, 0, 0, 2, Time.now.utc, {}, 0)
    assert_equal "private_message_not_allowed",
                 DiscourseCyberforumsAiNative::ProposalBuilder.build(t_pm, answer_post: ans)[:reason]

    # ai-noindex tag
    t_noindex = V02Topic.new(503, "Noindex", "noindex", 6, pub_cat, "regular", true, nil, [V02Tag.new(1, "ai-noindex")], user, 0, 0, 2, Time.now.utc, {}, 0)
    assert_equal "ai_noindex_tagged",
                 DiscourseCyberforumsAiNative::ProposalBuilder.build(t_noindex, answer_post: ans)[:reason]

    # ai-doc-synced tag
    t_synced = V02Topic.new(504, "Synced", "synced", 6, pub_cat, "regular", true, nil, [V02Tag.new(2, "ai-doc-synced")], user, 0, 0, 2, Time.now.utc, { "cocobook_proposal_id" => "prop-77" }, 0)
    res_synced = DiscourseCyberforumsAiNative::ProposalBuilder.build(t_synced, answer_post: ans)
    assert_equal false, res_synced[:eligible]
    assert_equal true, res_synced[:already_synced]
    assert_equal "already_synced", res_synced[:reason]
    assert_equal "prop-77", res_synced[:proposal_id]

    # Unsolved topic
    t_unsolved = V02Topic.new(505, "Unsolved", "unsolved", 6, pub_cat, "regular", true, nil, [], user, 0, 0, 2, Time.now.utc, {}, 0)
    assert_equal "topic_not_solved",
                 DiscourseCyberforumsAiNative::ProposalBuilder.build(t_unsolved, answer_post: nil)[:reason]
  end

  def test_proposal_builder_falls_back_to_default_book_slug_when_unmapped
    unmapped_cat = V02Category.new(88, "DemoDNS", "demodns", nil, "", 0, false)
    assert_equal "cyberforums",
                 DiscourseCyberforumsAiNative::ProposalBuilder.resolve_target_book_slug(unmapped_cat)
  end

  # --- CocobookClient tests ---

  def test_cocobook_client_rejects_non_https_and_host_mismatch
    client = DiscourseCyberforumsAiNative::CocobookClient

    assert_raises(DiscourseCyberforumsAiNative::CocobookClient::ConfigError) do
      client.validate_endpoint!("http://mcp.cocobook.com/v1/docs/agent")
    end

    assert_raises(DiscourseCyberforumsAiNative::CocobookClient::ConfigError) do
      client.validate_endpoint!("https://evil.example.com/v1/docs/agent")
    end

    uri = client.validate_endpoint!("https://mcp.cocobook.com/v1/docs/agent")
    assert_equal "https", uri.scheme
    assert_equal "mcp.cocobook.com", uri.host
  end

  def test_cocobook_client_enforces_auto_apply_false_and_sends_valid_rpc
    client = DiscourseCyberforumsAiNative::CocobookClient

    assert_raises(ArgumentError) do
      client.build_rpc_payload(
        proposed_html: "<p>test</p>",
        proposed_name: "Test",
        proposed_summary: "Summary",
        auto_apply: true,
      )
    end

    assert_raises(ArgumentError) do
      client.submit_proposal(
        proposed_html: "<p>test</p>",
        proposed_name: "Test",
        proposed_summary: "Summary",
        pat: "cb_pat_valid_token_1234",
        auto_apply: true,
      )
    end

    assert_raises(DiscourseCyberforumsAiNative::CocobookClient::ConfigError) do
      client.submit_proposal(
        proposed_html: "<p>test</p>",
        proposed_name: "Test",
        proposed_summary: "Summary",
        pat: "",
      )
    end

    captured = {}
    fake_http = lambda do |uri, headers, body_json, timeout|
      captured[:uri] = uri.to_s
      captured[:headers] = headers
      captured[:payload] = JSON.parse(body_json)
      captured[:timeout] = timeout
      rpc_resp = {
        "jsonrpc" => "2.0",
        "id" => 1,
        "result" => {
          "content" => [
            {
              "type" => "text",
              "text" => JSON.generate(
                "proposal_id" => "prop-2026-01",
                "review_url" => "https://docs.cocobook.com/cocobook/agent?proposal=prop-2026-01",
              ),
            },
          ],
        },
      }
      [200, JSON.generate(rpc_resp)]
    end

    result = client.submit_proposal(
      proposed_html: "<h1>Title</h1>",
      proposed_name: "Title",
      proposed_summary: "Summary",
      target_book_slug: "motucloud",
      source_url: "https://meta.cyberforums.com/t/test/401",
      pat: "cb_pat_secret_token_9999",
      http_executor: fake_http,
    )

    assert_equal true, result[:ok]
    assert_equal "prop-2026-01", result[:proposal_id]
    assert_equal "https://docs.cocobook.com/cocobook/agent?proposal=prop-2026-01", result[:review_url]

    assert_equal "https://mcp.cocobook.com/v1/docs/agent", captured[:uri]
    assert_equal 15, captured[:timeout]
    assert_equal "Bearer cb_pat_secret_token_9999", captured[:headers]["Authorization"]
    assert_equal "tools/call", captured[:payload]["method"]
    assert_equal "docs_agent_submit_proposal", captured[:payload]["params"]["name"]
    assert_equal false, captured[:payload]["params"]["arguments"]["auto_apply"]
    assert_equal "motucloud", captured[:payload]["params"]["arguments"]["book_slug"]
  end

  def test_cocobook_client_redacts_secrets_in_error_responses
    fake_http = lambda do |_uri, _headers, _body_json, _timeout|
      [401, "Unauthorized for cb_pat_leaked_token_7777"]
    end

    err = assert_raises(DiscourseCyberforumsAiNative::CocobookClient::RequestError) do
      DiscourseCyberforumsAiNative::CocobookClient.submit_proposal(
        proposed_html: "<p>x</p>",
        proposed_name: "X",
        proposed_summary: "S",
        pat: "cb_pat_leaked_token_7777",
        http_executor: fake_http,
      )
    end

    refute_includes err.message, "cb_pat_leaked_token_7777"
    assert_includes err.message, "[redacted-secret]"
  end

  # --- Tool 4: TopVotedRequests tests ---

  def test_top_voted_requests_schema_scopes_and_likes_fallback_items
    tool = DiscourseCyberforumsAiNative::McpTools::TopVotedRequests

    assert_equal [DiscourseMcp::Scopes::CONTENT_READ], tool::REQUIRED_SCOPES
    assert_equal "object", tool::OUTPUT_SCHEMA[:type]
    assert_equal false, tool::OUTPUT_SCHEMA[:additionalProperties]
    assert_equal %w[requests meta], tool::OUTPUT_SCHEMA[:required]

    # Without ActiveRecord, safely degrades to likes_fallback (topic_voting_column -> nil)
    assert_nil tool.topic_voting_column

    cat = V02Category.new(6, "MotuCloud", "motucloud", nil, "", 5, false)
    author = V02User.new(11, "alice", [])
    guardian = V02Guardian.new(V02User.new(2, "ailab", [48]), false)
    now = Time.now.utc

    t1 = V02Topic.new(
      701,
      "支持 WebP 批量转换",
      "webp-batch",
      6,
      cat,
      "regular",
      true,
      nil,
      [V02Tag.new(1, "feature"), V02Tag.new(2, "status-planned")],
      author,
      19,
      200,
      5,
      now - 3600,
      {},
      42,
    )
    p1 = V02Post.new(7001, 701, 1, "希望增加批量 WebP 转换功能", nil, false)

    voting_items = tool.build_items(
      [t1],
      guardian: guardian,
      vote_source: "topic_voting",
      first_posts_by_topic_id: { 701 => p1 },
    )
    assert_equal 42, voting_items.first[:votes]
    assert_equal "status-planned", voting_items.first[:status_tag]
    assert_equal "alice", voting_items.first[:author]
    assert_equal 4, voting_items.first[:reply_count]
    assert_equal "motucloud", voting_items.first[:category_slug]
    assert_includes voting_items.first[:excerpt], "WebP"

    fallback_items = tool.build_items(
      [t1],
      guardian: guardian,
      vote_source: "likes_fallback",
      first_posts_by_topic_id: { 701 => p1 },
    )
    assert_equal 19, fallback_items.first[:votes]

    # Access control rejects regular users
    regular_ctx = Struct.new(:guardian).new(V02Guardian.new(V02User.new(9, "guest", [10]), false))
    assert_raises(DiscourseMcp::ToolError) do
      tool.call(arguments: {}, request_context: regular_ctx)
    end
  end

  # --- Tool 5: BugPulse tests ---

  def test_bug_pulse_aggregates_by_category_unanswered_and_cooccurring_tags
    tool = DiscourseCyberforumsAiNative::McpTools::BugPulse

    assert_equal [DiscourseMcp::Scopes::CONTENT_READ], tool::REQUIRED_SCOPES
    assert_equal "object", tool::OUTPUT_SCHEMA[:type]
    assert_equal false, tool::OUTPUT_SCHEMA[:additionalProperties]
    assert_equal %w[summary by_category unanswered_bugs top_cooccurring_tags meta],
                 tool::OUTPUT_SCHEMA[:required]

    cat_a = V02Category.new(6, "MotuCloud", "motucloud", nil, "", 10, false)
    cat_b = V02Category.new(15, "WordPress", "wordpress", nil, "", 10, false)
    u1 = V02User.new(1, "user1", [])
    u2 = V02User.new(2, "user2", [])
    guardian = V02Guardian.new(V02User.new(99, "ailab", [48]), false)
    now = Time.utc(2026, 11, 27, 12, 0, 0)

    # Bug 1: Open, unanswered 30h ago (oldest)
    b1 = V02Topic.new(
      801, "OSS upload timeout", "oss-timeout", 6, cat_a, "regular", true, nil,
      [V02Tag.new(1, "bug"), V02Tag.new(2, "oss"), V02Tag.new(3, "cdn")],
      u1, 3, 50, 1, now - (30 * 3600), {}, 0
    )
    # Bug 2: Open, unanswered 15h ago
    b2 = V02Topic.new(
      802, "CDN purge delay", "cdn-purge", 6, cat_a, "regular", true, nil,
      [V02Tag.new(1, "bug"), V02Tag.new(3, "cdn")],
      u2, 1, 20, 1, now - (15 * 3600), {}, 0
    )
    # Bug 3: Open, only 4h ago (not over 12h threshold)
    b3 = V02Topic.new(
      803, "Fresh bug", "fresh-bug", 6, cat_a, "regular", true, nil,
      [V02Tag.new(1, "bug"), V02Tag.new(3, "cdn")],
      u1, 0, 10, 1, now - (4 * 3600), {}, 0
    )
    # Bug 4: Resolved via DiscourseSolved
    b4 = V02Topic.new(
      804, "Solved bug", "solved-bug", 15, cat_b, "regular", true, nil,
      [V02Tag.new(1, "bug"), V02Tag.new(4, "wpsss")],
      u2, 5, 100, 3, now - (48 * 3600), {}, 0
    )
    # Bug 5: Resolved via status-resolved tag
    b5 = V02Topic.new(
      805, "Tag resolved bug", "tag-resolved", 15, cat_b, "regular", true, nil,
      [V02Tag.new(1, "bug"), V02Tag.new(5, "status-resolved"), V02Tag.new(4, "wpsss")],
      u2, 2, 40, 2, now - (20 * 3600), {}, 0
    )

    agg = tool.aggregate_topics(
      [b2, b1, b3, b4, b5],
      solved_topic_ids: [804],
      now: now,
      unanswered_hours: 12,
      limit: 15,
      guardian: guardian,
    )

    assert_equal 5, agg[:summary][:total_bugs]
    assert_equal 2, agg[:summary][:resolved_bugs]
    assert_equal 3, agg[:summary][:open_bugs]
    assert_equal 2, agg[:summary][:unanswered_over_threshold]

    # by_category sorted by open_bugs DESC
    assert_equal 2, agg[:by_category].length
    assert_equal "motucloud", agg[:by_category][0][:category_slug]
    assert_equal 3, agg[:by_category][0][:open_bugs]
    assert_equal 2, agg[:by_category][0][:unanswered_over_threshold]
    assert_equal "wordpress", agg[:by_category][1][:category_slug]
    assert_equal 2, agg[:by_category][1][:resolved_bugs]
    assert_equal 0, agg[:by_category][1][:open_bugs]

    # Oldest unanswered first
    assert_equal [801, 802], agg[:unanswered_bugs].map { |b| b[:topic_id] }
    assert_equal 30, agg[:unanswered_bugs][0][:hours_unanswered]
    assert_equal 15, agg[:unanswered_bugs][1][:hours_unanswered]

    # Top co-occurring tags (excluding "bug")
    refute_includes agg[:top_cooccurring_tags].map { |t| t[:tag] }, "bug"
    assert_equal "cdn", agg[:top_cooccurring_tags].first[:tag]
    assert_equal 3, agg[:top_cooccurring_tags].first[:count]
    assert_equal "wpsss", agg[:top_cooccurring_tags][1][:tag]
    assert_equal 2, agg[:top_cooccurring_tags][1][:count]

    # Access control rejects regular users
    regular_ctx = Struct.new(:guardian).new(V02Guardian.new(V02User.new(9, "guest", [10]), false))
    assert_raises(DiscourseMcp::ToolError) do
      tool.call(arguments: {}, request_context: regular_ctx)
    end
  end

  def test_support_hard_excludes_private_and_template_category_ids
    support = DiscourseCyberforumsAiNative::McpTools::Support
    [3, 23, 56, 64].each do |id|
      assert support.excluded_category_id?(id), "Expected category #{id} to be excluded"
    end
    refute support.excluded_category_id?(6)
    refute support.excluded_category_id?(15)
  end

  def test_proposal_builder_enforces_html_size_limit
    oversized = "a" * 300_000
    assert_raises(ArgumentError) do
      DiscourseCyberforumsAiNative::ProposalBuilder.markdown_to_safe_html(oversized)
    end
  end
end
