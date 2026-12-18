# frozen_string_literal: true

require_relative "../support/v02_test_helper"

class V02UnitTest < Minitest::Test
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

    # Fail closed when configured_endpoint is blank (no self-validating tautology)
    orig_endpoint = SiteSetting.cyberforums_ai_native_cocobook_endpoint
    begin
      SiteSetting.cyberforums_ai_native_cocobook_endpoint = ""
      assert_raises(DiscourseCyberforumsAiNative::CocobookClient::ConfigError) do
        client.validate_endpoint!("https://evil.example.com/v1/docs/agent")
      end
      assert_raises(DiscourseCyberforumsAiNative::CocobookClient::ConfigError) do
        client.submit_proposal(
          proposed_html: "<p>x</p>",
          proposed_name: "X",
          proposed_summary: "S",
          endpoint: "https://evil.example.com/v1/docs/agent",
          pat: "cb_pat_valid_token_1234",
          http_executor: ->(*) { flunk "must not execute HTTP when configured_endpoint is blank" },
        )
      end
    ensure
      SiteSetting.cyberforums_ai_native_cocobook_endpoint = orig_endpoint
    end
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

    assert_equal [DiscourseCyberforumsAiNative::DOC_CANDIDATES_SCOPE], tool::REQUIRED_SCOPES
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

    assert_equal [DiscourseCyberforumsAiNative::DOC_CANDIDATES_SCOPE], tool::REQUIRED_SCOPES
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

  def test_bug_pulse_enforces_hard_limit_1000_and_reports_truncated
    tool = DiscourseCyberforumsAiNative::McpTools::BugPulse
    assert_equal 1000, tool::MAX_TOPICS_SCAN
    assert_includes tool::OUTPUT_SCHEMA[:properties][:meta][:required], "truncated"

    cat_a = V02Category.new(6, "MotuCloud", "motucloud", nil, "", 10, false)
    u1 = V02User.new(1, "user1", [])
    now = Time.now.utc
    topics_batch = Array.new(1000) do |idx|
      V02Topic.new(
        10_000 + idx, "Bug #{idx}", "bug-#{idx}", 6, cat_a, "regular", true, nil,
        [V02Tag.new(1, "bug")], u1, 0, 5, 1, now - (24 * 3600), {}, 0
      )
    end

    applied_limit = nil
    fake_scope = Object.new
    %i[where joins includes distinct order].each do |m|
      fake_scope.define_singleton_method(m) { |*| fake_scope }
    end
    fake_scope.define_singleton_method(:limit) do |n|
      applied_limit = n
      fake_scope
    end
    fake_scope.define_singleton_method(:to_a) { topics_batch.first(applied_limit || 0) }

    support = DiscourseCyberforumsAiNative::McpTools::Support
    orig_scope = support.method(:public_listable_topics_scope)
    staff_guardian = V02Guardian.new(V02User.new(1, "admin", [3]), true)
    staff_ctx = Struct.new(:guardian).new(staff_guardian)

    begin
      support.define_singleton_method(:public_listable_topics_scope) { |*| fake_scope }
      res = tool.call(arguments: { "days" => 90, "limit" => 5 }, request_context: staff_ctx)
      meta = res[:structuredContent][:meta]
      assert_equal 1000, applied_limit
      assert_equal true, meta[:truncated]
      assert_equal 1000, res[:structuredContent][:summary][:total_bugs]
    ensure
      support.define_singleton_method(:public_listable_topics_scope, orig_scope)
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

  def test_doc_candidates_filters_restricted_tags_via_visible_tag_names
    cat = V02Category.new(6, "MotuCloud", "motucloud", nil, "", 5, false)
    author = V02User.new(11, "alice", [])
    guardian = V02Guardian.new(V02User.new(2, "ailab", [48]), false)
    now = Time.now.utc

    public_tag = V02Tag.new(10, "wordpress")
    secret_tag = V02Tag.new(99, "staff-only-secret")
    topic = V02Topic.new(
      901, "Public solved topic", "public-solved", 6, cat, "regular", true, nil,
      [public_tag, secret_tag], author, 12, 100, 3, now - 3600, {}, 0
    )
    topic.define_singleton_method(:read_attribute) do |attr|
      case attr
      when :solved_post_number then 2
      when :solved_accepted_at then now - 1800
      else super(attr)
      end
    end

    fake_scope = Object.new
    %i[joins where includes select order limit].each do |m|
      fake_scope.define_singleton_method(m) { |*| fake_scope }
    end
    fake_scope.define_singleton_method(:to_a) { [topic] }

    support = DiscourseCyberforumsAiNative::McpTools::Support
    orig_scope = support.method(:public_listable_topics_scope)
    helpers = DiscourseMcp::ToolHelpers
    had_vti = helpers.respond_to?(:visible_tag_ids)
    orig_vti = had_vti ? helpers.method(:visible_tag_ids) : nil

    begin
      support.define_singleton_method(:public_listable_topics_scope) { |*| fake_scope }
      helpers.define_singleton_method(:visible_tag_ids) { |_topics, _g| [10] }

      rows = DiscourseCyberforumsAiNative::McpTools::DocCandidates.send(
        :fetch_solved_candidates,
        guardian: guardian,
        since: now - 86_400,
        limit: 10,
        excluded_tags: [],
      )

      assert_equal 1, rows.length
      assert_equal ["wordpress"], rows.first[:tags]
      refute_includes rows.first[:tags], "staff-only-secret"
    ensure
      support.define_singleton_method(:public_listable_topics_scope, orig_scope)
      if had_vti
        helpers.define_singleton_method(:visible_tag_ids, orig_vti)
      else
        helpers.singleton_class.remove_method(:visible_tag_ids)
      end
    end
  end

  def test_doc_proposals_find_topic_enforces_guardian_ensure_can_see
    unless defined?(::ApplicationController)
      Object.const_set(:ApplicationController, Class.new do
        def self.requires_plugin(_); end
        def self.before_action(*); end
      end)
    end
    unless Discourse.const_defined?(:NotFound)
      Discourse.const_set(:NotFound, Class.new(StandardError))
    end
    unless Discourse.const_defined?(:InvalidAccess)
      Discourse.const_set(:InvalidAccess, Class.new(StandardError))
    end
    unless defined?(::Topic)
      Object.const_set(:Topic, Class.new)
    end

    require_relative "../../app/controllers/discourse_cyberforums_ai_native/doc_proposals_controller"

    restricted_topic = Object.new
    fake_rel = Object.new
    fake_rel.define_singleton_method(:find_by) { |id:| id == 77 ? restricted_topic : nil }

    had_includes = ::Topic.respond_to?(:includes)
    orig_includes = had_includes ? ::Topic.method(:includes) : nil
    begin
      ::Topic.define_singleton_method(:includes) { |*| fake_rel }

      ctrl = DiscourseCyberforumsAiNative::DocProposalsController.new
      ctrl.define_singleton_method(:params) { { topic_id: "77" } }
      blocking_guardian = Object.new
      blocking_guardian.define_singleton_method(:ensure_can_see!) do |_record|
        raise Discourse::InvalidAccess
      end
      ctrl.define_singleton_method(:guardian) { blocking_guardian }

      assert_raises(Discourse::InvalidAccess) do
        ctrl.send(:find_topic!)
      end

      allowing_guardian = Object.new
      seen = nil
      allowing_guardian.define_singleton_method(:ensure_can_see!) { |record| seen = record }
      ctrl.define_singleton_method(:guardian) { allowing_guardian }

      assert_same restricted_topic, ctrl.send(:find_topic!)
      assert_same restricted_topic, seen
    ensure
      if had_includes
        ::Topic.define_singleton_method(:includes, orig_includes)
      else
        ::Topic.singleton_class.remove_method(:includes)
      end
    end
  end
end
