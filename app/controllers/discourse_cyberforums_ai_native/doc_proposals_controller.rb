# frozen_string_literal: true

module DiscourseCyberforumsAiNative
  class DocProposalsController < ::ApplicationController
    requires_plugin DiscourseCyberforumsAiNative::PLUGIN_NAME

    before_action :ensure_logged_in
    before_action :ensure_staff
    before_action :ensure_propose_enabled

    def preview
      topic = find_topic!
      draft = ProposalBuilder.build(topic)
      render_json_dump(draft)
    end

    def create
      topic = find_topic!
      draft = ProposalBuilder.build(topic)

      unless draft[:eligible]
        return render_json_error(
          I18n.t("cyberforums_ai_native.errors.topic_not_eligible", reason: draft[:reason]),
          status: 422,
        )
      end

      pat = CocobookClient.configured_pat
      if pat.empty?
        return render_json_error(
          I18n.t("cyberforums_ai_native.errors.cocobook_pat_missing"),
          status: 422,
        )
      end

      submitted_title = params[:title].to_s.strip
      submitted_title = draft[:title] if submitted_title.empty?

      submitted_markdown = params[:markdown].to_s.strip
      submitted_markdown = draft[:markdown] if submitted_markdown.empty?

      target_book_slug = params[:target_book_slug].to_s.strip
      target_book_slug = draft[:target_book_slug] if target_book_slug.empty?

      # Second-pass redaction defense before sending any content externally
      title_redacted = Redactor.redact(ProposalBuilder.strip_emoji(submitted_title))
      md_redacted = Redactor.redact(ProposalBuilder.strip_emoji(submitted_markdown))
      proposed_html = ProposalBuilder.markdown_to_safe_html(md_redacted[:text], title: title_redacted[:text])

      category_name = topic.category&.name.to_s
      summary = "Cyberforums Solved topic ##{topic.id} (#{category_name}) 知识飞轮脱敏提案"

      result =
        CocobookClient.submit_proposal(
          proposed_html: proposed_html,
          proposed_name: title_redacted[:text],
          proposed_summary: summary,
          target_book_slug: target_book_slug,
          source_url: draft[:source_url],
          auto_apply: false,
        )

      tag_as_candidate(topic)
      save_proposal_id(topic, result[:proposal_id])

      render_json_dump(
        ok: true,
        proposal_id: result[:proposal_id],
        review_url: result[:review_url],
      )
    rescue CocobookClient::Error, ArgumentError => e
      safe_message = Redactor.redact(e.message.to_s)[:text]
      render_json_error(safe_message, status: 422)
    end

    private

    def ensure_propose_enabled
      unless SiteSetting.cyberforums_ai_native_cocobook_propose_enabled
        raise Discourse::NotFound
      end
    end

    def find_topic!
      topic_id = params[:topic_id].to_i
      raise Discourse::NotFound if topic_id <= 0

      topic = Topic.includes(:category, :tags).find_by(id: topic_id)
      raise Discourse::NotFound if topic.nil?

      guardian.ensure_can_see!(topic)
      topic
    end

    def tag_as_candidate(topic)
      return unless SiteSetting.try(:tagging_enabled) && defined?(DiscourseTagging)

      candidate_tag = McpTools::Support.doc_candidate_tag_name
      existing = topic.tags.map(&:name)
      return if existing.any? { |name| name.casecmp?(candidate_tag) }

      DiscourseTagging.tag_topic_by_names(topic, guardian, existing + [candidate_tag])
    rescue StandardError => e
      Rails.logger.warn(
        "[discourse-cyberforums-ai-native] Failed to tag topic #{topic.id}: #{e.class}",
      )
    end

    def save_proposal_id(topic, proposal_id)
      return if proposal_id.to_s.strip.empty?

      topic.custom_fields["cocobook_proposal_id"] = proposal_id.to_s.strip
      topic.save_custom_fields(true)
    end
  end
end
