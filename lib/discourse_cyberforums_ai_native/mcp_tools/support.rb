# frozen_string_literal: true

module DiscourseCyberforumsAiNative
  module McpTools
    module Support
      EXCLUDED_CATEGORY_IDS = [3, 23, 56, 64].freeze

      DEFAULT_NOISE_PATTERNS = [
        /\A(?:category:\d+|order:\w+|in:\w+|status:\w+|#\S+)(?:\s+(?:category:\d+|order:\w+|in:\w+|status:\w+|#\S+))*\z/i,
        /\A\s*\z/,
      ].freeze

      module_function

      def excluded_category_id?(category_id)
        EXCLUDED_CATEGORY_IDS.include?(category_id.to_i)
      end

      def noindex_tag_name
        SiteSetting.cyberforums_ai_native_noindex_tag.to_s.strip.presence || "ai-noindex"
      end

      def doc_candidate_tag_name
        SiteSetting.cyberforums_ai_native_doc_candidate_tag.to_s.strip.presence ||
          "ai-doc-candidate"
      end

      def doc_synced_tag_name
        SiteSetting.cyberforums_ai_native_doc_synced_tag.to_s.strip.presence || "ai-doc-synced"
      end

      def public_categories_scope(guardian)
        Category.secured(guardian).where(read_restricted: false).where.not(id: EXCLUDED_CATEGORY_IDS)
      end

      def public_listable_topics_scope(guardian, exclude_tags: [noindex_tag_name])
        scope =
          Topic
            .listable_topics
            .secured(guardian)
            .where(archetype: Archetype.default)
            .where.not(category_id: EXCLUDED_CATEGORY_IDS)
            .joins(:category)
            .where(categories: { read_restricted: false })

        exclude_tagged_topics(scope, exclude_tags)
      end

      def resolve_public_category_ids(guardian, category_slug)
        slug = category_slug.to_s.strip
        return nil if slug.empty?

        category = public_categories_scope(guardian).find_by("LOWER(slug) = ?", slug.downcase)
        if category.nil?
          raise DiscourseMcp::ToolError,
                I18n.t("cyberforums_ai_native.errors.category_not_found")
        end

        [category.id] +
          public_categories_scope(guardian).where(parent_category_id: category.id).pluck(:id)
      end

      def exclude_tagged_topics(scope, tag_names)
        names = Array(tag_names).map { |t| t.to_s.strip.downcase }.reject(&:empty?).uniq
        return scope if names.empty?

        excluded_tag_ids = Tag.where("LOWER(name) IN (?)", names).pluck(:id)
        return scope if excluded_tag_ids.empty?

        scope.where(
          "NOT EXISTS (SELECT 1 FROM topic_tags tt WHERE tt.topic_id = topics.id AND tt.tag_id IN (?))",
          excluded_tag_ids,
        )
      end

      def ensure_solved_enabled!
        if !defined?(DiscourseSolved::SolvedTopic) || !SiteSetting.try(:solved_enabled)
          raise DiscourseMcp::ToolError, I18n.t("cyberforums_ai_native.errors.solved_plugin_disabled")
        end
      end

      def ensure_doc_candidates_access!(guardian)
        user = guardian&.user
        return true if guardian&.is_staff?

        allowed_ids =
          if SiteSetting.respond_to?(:cyberforums_ai_native_doc_candidates_allowed_groups_map)
            Array(SiteSetting.cyberforums_ai_native_doc_candidates_allowed_groups_map).map(&:to_i)
          else
            SiteSetting
              .cyberforums_ai_native_doc_candidates_allowed_groups
              .to_s
              .split("|")
              .map(&:to_i)
              .select(&:positive?)
          end

        if user && allowed_ids.any? && user.in_any_groups?(allowed_ids)
          return true
        end

        raise DiscourseMcp::ToolError,
              I18n.t("cyberforums_ai_native.errors.doc_candidates_forbidden")
      end

      def compiled_noise_patterns
        raw = SiteSetting.cyberforums_ai_native_search_noise_patterns.to_s
        custom =
          raw
            .split("|")
            .map(&:strip)
            .reject(&:empty?)
            .map do |pattern|
              Regexp.new(pattern, Regexp::IGNORECASE)
            rescue RegexpError
              nil
            end
            .compact

        (DEFAULT_NOISE_PATTERNS + custom).uniq
      end

      def noise_search_term?(term, patterns = compiled_noise_patterns)
        cleaned = term.to_s.strip
        return true if cleaned.length < 2

        patterns.any? { |regex| regex.match?(cleaned) }
      end

      def category_url(category, parent_slug: nil)
        base = Discourse.base_url.to_s.chomp("/")
        slug = category.slug.to_s.strip
        if !slug.empty? && parent_slug && !parent_slug.to_s.strip.empty?
          "#{base}/c/#{parent_slug}/#{slug}/#{category.id}"
        elsif !slug.empty?
          "#{base}/c/#{slug}/#{category.id}"
        else
          "#{base}/c/#{category.id}"
        end
      end

      def topic_url(topic)
        base = Discourse.base_url.to_s.chomp("/")
        slug = topic.slug.to_s.strip
        slug = "topic" if slug.empty?
        "#{base}/t/#{slug}/#{topic.id}"
      end

      def post_url(topic, post_number)
        "#{topic_url(topic)}/#{post_number}"
      end

      def excerpt_text(raw, max_chars: 600)
        text = raw.to_s.gsub(/\r\n?/, "\n").gsub(/[ \t]+/, " ").gsub(/\n{3,}/, "\n\n").strip
        return "" if text.empty?
        return text if text.length <= max_chars

        "#{text[0, max_chars - 1].rstrip}…"
      end

      def visible_tag_names(topic, guardian, visible_tag_ids = nil)
        tags = Array(topic.tags)
        return [] if tags.empty?

        if visible_tag_ids
          tags.select { |t| visible_tag_ids.include?(t.id) }.map(&:name)
        elsif defined?(DiscourseMcp::ToolHelpers) &&
              DiscourseMcp::ToolHelpers.respond_to?(:visible_tag_ids)
          ids = DiscourseMcp::ToolHelpers.visible_tag_ids([topic], guardian)
          tags.select { |t| ids.include?(t.id) }.map(&:name)
        else
          tags.map(&:name)
        end
      end
    end
  end
end
