# frozen_string_literal: true

require_relative "../support/v02_test_helper"

class V02UnitTest < Minitest::Test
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

  def test_proposal_builder_enforces_html_size_limit
    oversized = "a" * 300_000
    assert_raises(ArgumentError) do
      DiscourseCyberforumsAiNative::ProposalBuilder.markdown_to_safe_html(oversized)
    end
  end
end
