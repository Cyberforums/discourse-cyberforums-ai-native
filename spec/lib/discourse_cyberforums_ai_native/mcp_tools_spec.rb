# frozen_string_literal: true

require "rails_helper"

describe DiscourseCyberforumsAiNative::McpTools do
  fab!(:user)
  fab!(:staff_user, :admin)
  fab!(:allowed_group, :group)
  fab!(:group_member) do
    u = Fabricate(:user)
    allowed_group.add(u)
    u
  end

  fab!(:public_category) do
    Fabricate(:category, name: "MotuCloud", slug: "motucloud", read_restricted: false)
  end
  fab!(:private_group, :group)
  fab!(:private_category) do
    Fabricate(:private_category, name: "Manager", slug: "administration", group: private_group)
  end
  fab!(:noindex_tag) { Fabricate(:tag, name: "ai-noindex") }
  fab!(:candidate_tag) { Fabricate(:tag, name: "ai-doc-candidate") }
  fab!(:synced_tag) { Fabricate(:tag, name: "ai-doc-synced") }

  before do
    SiteSetting.cyberforums_ai_native_enabled = true
    SiteSetting.tagging_enabled = true
    SiteSetting.solved_enabled = true if SiteSetting.respond_to?(:solved_enabled=)
    SiteSetting.cyberforums_ai_native_doc_candidates_allowed_groups =
      "#{Group::AUTO_GROUPS[:staff]}|#{allowed_group.id}"
  end

  def mark_solved!(topic, post, accepter:)
    solved_topic = DiscourseSolved::SolvedTopic.create!(topic: topic)
    DiscourseSolved::TopicAnswer.create!(
      solved_topic: solved_topic,
      answer_post_id: post.id,
      accepter_user_id: accepter.id,
    )
  end

  describe "DiscourseMcp.registry registration" do
    it "registers all 3 read-only tools without monkey-patching core" do
      %w[
        cyberforums_catalog
        cyberforums_solved_search
        cyberforums_doc_candidates
      ].each do |tool_name|
        primitive = DiscourseMcp.registry.find(:tool, tool_name)
        expect(primitive).to be_present
        expect(primitive.risk).to eq(:read)
        expect(primitive.annotations["readOnlyHint"]).to eq(true)
        expect(primitive.annotations["destructiveHint"]).to eq(false)
      end
    end
  end

  describe DiscourseCyberforumsAiNative::McpTools::Catalog do
    let(:request_context) do
      instance_double(DiscourseMcp::RequestContext, user: user, guardian: user.guardian)
    end

    it "returns public categories with CocoBook mappings and excludes private categories" do
      result =
        described_class.call(arguments: {}, request_context: request_context).fetch(
          :structuredContent,
        )

      slugs = result[:categories].map { |c| c[:slug] }
      expect(slugs).to include("motucloud")
      expect(slugs).not_to include("administration")

      motu = result[:categories].find { |c| c[:slug] == "motucloud" }
      expect(motu[:official_url]).to eq("https://motucloud.com")
      expect(motu[:cocobook_books].map { |b| b[:slug] }).to include("motucloud")
    end

    it "raises ToolError when filtering by an inaccessible private category slug" do
      expect do
        described_class.call(
          arguments: { "parent_slug" => "administration" },
          request_context: request_context,
        )
      end.to raise_error(DiscourseMcp::ToolError)
    end
  end

  describe DiscourseCyberforumsAiNative::McpTools::SolvedSearch do
    let(:request_context) do
      instance_double(DiscourseMcp::RequestContext, user: user, guardian: user.guardian)
    end

    it "returns solved public topics and strictly excludes ai-noindex, private categories, and PMs" do
      skip "DiscourseSolved not loaded" unless defined?(DiscourseSolved::SolvedTopic)

      public_topic =
        Fabricate(:topic, title: "MotuCloud OSS CDN setup guide", category: public_category)
      Fabricate(:post, topic: public_topic, raw: "How do I configure MotuCloud OSS CDN?")
      answer =
        Fabricate(
          :post,
          topic: public_topic,
          raw: "Set MOTU_OSS_BUCKET and purge edge cache in MotuCloud panel.",
        )
      mark_solved!(public_topic, answer, accepter: staff_user)

      noindex_topic =
        Fabricate(
          :topic,
          title: "MotuCloud internal draft with ai-noindex",
          category: public_category,
          tags: [noindex_tag],
        )
      Fabricate(:post, topic: noindex_topic, raw: "MotuCloud secret draft")
      noindex_ans = Fabricate(:post, topic: noindex_topic, raw: "MotuCloud private answer")
      mark_solved!(noindex_topic, noindex_ans, accepter: staff_user)

      private_topic =
        Fabricate(:topic, title: "MotuCloud secret manager topic", category: private_category)
      Fabricate(:post, topic: private_topic, raw: "MotuCloud manager question")
      private_ans = Fabricate(:post, topic: private_topic, raw: "MotuCloud manager answer")
      mark_solved!(private_topic, private_ans, accepter: staff_user)

      pm_topic =
        Fabricate(
          :private_message_topic,
          title: "MotuCloud secret PM",
          user: user,
          topic_allowed_users: [
            Fabricate.build(:topic_allowed_user, user: user),
            Fabricate.build(:topic_allowed_user, user: staff_user),
          ],
        )
      Fabricate(:post, topic: pm_topic, user: user, raw: "MotuCloud PM question")
      pm_ans = Fabricate(:post, topic: pm_topic, user: staff_user, raw: "MotuCloud PM answer")
      mark_solved!(pm_topic, pm_ans, accepter: staff_user)

      result =
        described_class.call(
          arguments: { "query" => "MotuCloud", "category_slug" => "motucloud" },
          request_context: request_context,
        ).fetch(:structuredContent)

      returned_ids = result[:results].map { |r| r[:topic_id] }
      expect(returned_ids).to eq([public_topic.id])
      expect(result[:results].first[:accepted_answer_excerpt]).to include("MOTU_OSS_BUCKET")
      expect(result[:meta][:excluded_tag]).to eq("ai-noindex")
    end
  end

  describe DiscourseCyberforumsAiNative::McpTools::DocCandidates do
    it "rejects regular non-staff users outside allowed groups" do
      ctx = instance_double(DiscourseMcp::RequestContext, user: user, guardian: user.guardian)
      expect do
        described_class.call(arguments: {}, request_context: ctx)
      end.to raise_error(DiscourseMcp::ToolError)
    end

    it "allows authorized group members and filters out synced/noindex topics and bot search noise" do
      skip "DiscourseSolved not loaded" unless defined?(DiscourseSolved::SolvedTopic)

      cand_topic =
        Fabricate(
          :topic,
          title: "Windfonts offline CSS self-hosting",
          category: public_category,
          tags: [candidate_tag],
          like_count: 5,
        )
      Fabricate(:post, topic: cand_topic, raw: "Question about offline fonts")
      cand_ans = Fabricate(:post, topic: cand_topic, raw: "Download font kit and configure CSS")
      mark_solved!(cand_topic, cand_ans, accepter: staff_user)

      synced_topic =
        Fabricate(
          :topic,
          title: "Already synced topic",
          category: public_category,
          tags: [synced_tag],
          like_count: 50,
        )
      Fabricate(:post, topic: synced_topic, raw: "Old question")
      synced_ans = Fabricate(:post, topic: synced_topic, raw: "Old answer")
      mark_solved!(synced_topic, synced_ans, accepter: staff_user)

      # Automated filter noise (must be excluded)
      3.times do
        SearchLog.create!(
          term: "category:62 order:latest",
          search_type: SearchLog.search_types[:full_page],
          ip_address: "127.0.0.1",
          crawler: false,
          likely_crawler: false,
        )
      end
      # Genuine human zero-hit searches (must be included)
      3.times do |i|
        SearchLog.create!(
          term: "deerlogin oidc pkce",
          search_type: SearchLog.search_types[:full_page],
          ip_address: "198.51.100.#{i + 1}",
          crawler: false,
          likely_crawler: false,
        )
      end

      ctx =
        instance_double(
          DiscourseMcp::RequestContext,
          user: group_member,
          guardian: group_member.guardian,
        )
      result = described_class.call(arguments: { "days" => 30 }, request_context: ctx).fetch(
        :structuredContent,
      )

      cand_ids = result[:solved_candidates].map { |c| c[:topic_id] }
      expect(cand_ids).to include(cand_topic.id)
      expect(cand_ids).not_to include(synced_topic.id)

      terms = result[:zero_hit_queries].map { |q| q[:term] }
      expect(terms).to include("deerlogin oidc pkce")
      expect(terms).not_to include("category:62 order:latest")
    end
  end
end
