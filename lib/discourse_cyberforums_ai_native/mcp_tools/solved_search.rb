# frozen_string_literal: true

module DiscourseCyberforumsAiNative
  module McpTools
    class SolvedSearch
      REQUIRED_SCOPES = [DiscourseMcp::Scopes::CONTENT_READ].freeze
      MAX_LIMIT = 20

      RESULT_SCHEMA =
        DiscourseMcp::OutputSchema.object(
          topic_id: DiscourseMcp::OutputSchema::INTEGER,
          title: DiscourseMcp::OutputSchema::STRING,
          url: DiscourseMcp::OutputSchema::STRING,
          category_id: DiscourseMcp::OutputSchema::INTEGER_OR_NULL,
          category_name: DiscourseMcp::OutputSchema::STRING_OR_NULL,
          category_slug: DiscourseMcp::OutputSchema::STRING_OR_NULL,
          tags: DiscourseMcp::OutputSchema::STRING_ARRAY,
          question_excerpt: DiscourseMcp::OutputSchema::STRING,
          accepted_answer_post_number: DiscourseMcp::OutputSchema::INTEGER,
          accepted_answer_url: DiscourseMcp::OutputSchema::STRING,
          accepted_answer_author: DiscourseMcp::OutputSchema::STRING_OR_NULL,
          accepted_answer_excerpt: DiscourseMcp::OutputSchema::STRING,
          accepted_at: DiscourseMcp::OutputSchema::STRING_OR_NULL,
          topic_updated_at: DiscourseMcp::OutputSchema::STRING_OR_NULL,
          like_count: DiscourseMcp::OutputSchema::INTEGER,
          views: DiscourseMcp::OutputSchema::INTEGER,
        )

      OUTPUT_SCHEMA =
        DiscourseMcp::OutputSchema.object(
          results: {
            type: "array",
            items: RESULT_SCHEMA,
          },
          meta: DiscourseMcp::OutputSchema.object(
            query: DiscourseMcp::OutputSchema::STRING,
            category_slug: DiscourseMcp::OutputSchema::STRING_OR_NULL,
            returned: DiscourseMcp::OutputSchema::INTEGER,
            excluded_tag: DiscourseMcp::OutputSchema::STRING,
          ),
        )

      def self.call(arguments:, request_context:)
        Support.ensure_solved_enabled!

        query = arguments.fetch("query").to_s.strip
        if query.empty?
          raise DiscourseMcp::ToolError, I18n.t("cyberforums_ai_native.errors.invalid_query")
        end

        guardian = request_context.guardian
        category_slug = arguments["category_slug"].to_s.strip
        limit = [[arguments.fetch("limit", 10).to_i, 1].max, MAX_LIMIT].min
        max_excerpt_chars = [[arguments.fetch("max_excerpt_chars", 600).to_i, 100].max, 2000].min

        scope = Support.public_listable_topics_scope(guardian)

        if !category_slug.empty?
          category =
            Support
              .public_categories_scope(guardian)
              .find_by("LOWER(slug) = ?", category_slug.downcase)
          if category.nil?
            raise DiscourseMcp::ToolError,
                  I18n.t("cyberforums_ai_native.errors.category_not_found")
          end

          allowed_cat_ids =
            [category.id] +
              Support
                .public_categories_scope(guardian)
                .where(parent_category_id: category.id)
                .pluck(:id)
          scope = scope.where(category_id: allowed_cat_ids)
        end

        like_pattern = "%#{ActiveRecord::Base.sanitize_sql_like(query)}%"

        # Join SolvedTopic -> TopicAnswer -> visible accepted Post + first Post
        solved_topics =
          scope
            .joins(
              "INNER JOIN discourse_solved_solved_topics dsst ON dsst.topic_id = topics.id",
            )
            .joins(
              "INNER JOIN discourse_solved_topic_answers dsta ON dsta.solved_topic_id = dsst.id",
            )
            .joins(
              "INNER JOIN posts answer_posts ON answer_posts.id = dsta.answer_post_id " \
                "AND answer_posts.deleted_at IS NULL AND answer_posts.hidden = FALSE",
            )
            .joins(
              "LEFT JOIN posts first_posts ON first_posts.topic_id = topics.id " \
                "AND first_posts.post_number = 1 AND first_posts.deleted_at IS NULL",
            )
            .where(
              "topics.title ILIKE :q OR answer_posts.raw ILIKE :q OR first_posts.raw ILIKE :q",
              q: like_pattern,
            )
            .includes(:category, :tags)
            .select(
              "topics.*",
              "dsta.answer_post_id AS solved_answer_post_id",
              "dsta.created_at AS solved_accepted_at",
            )
            .order("topics.like_count DESC, topics.views DESC, topics.updated_at DESC")
            .limit(limit * 2)
            .to_a

        # Deduplicate topics in case multiple answers exist, preserving rank order
        seen_topic_ids = {}
        unique_topics =
          solved_topics.select do |t|
            next false if seen_topic_ids[t.id]
            seen_topic_ids[t.id] = true
          end

        answer_post_ids = unique_topics.map { |t| t.read_attribute(:solved_answer_post_id) }.compact
        answer_posts_by_id =
          Post
            .where(id: answer_post_ids)
            .includes(:user)
            .each_with_object({}) { |p, h| h[p.id] = p }

        first_posts_by_topic_id =
          Post
            .where(topic_id: unique_topics.map(&:id), post_number: 1, deleted_at: nil)
            .each_with_object({}) { |p, h| h[p.topic_id] = p }

        visible_tag_ids =
          if defined?(DiscourseMcp::ToolHelpers) &&
               DiscourseMcp::ToolHelpers.respond_to?(:visible_tag_ids)
            DiscourseMcp::ToolHelpers.visible_tag_ids(unique_topics, guardian)
          else
            nil
          end

        items = []
        unique_topics.each do |topic|
          break if items.length >= limit
          next unless guardian.can_see?(topic)

          answer_post = answer_posts_by_id[topic.read_attribute(:solved_answer_post_id)]
          next if answer_post.nil? || !guardian.can_see?(answer_post)

          first_post = first_posts_by_topic_id[topic.id]
          question_raw =
            if first_post && guardian.can_see?(first_post)
              first_post.raw
            else
              ""
            end

          accepted_at_val = topic.read_attribute(:solved_accepted_at)

          items << {
            topic_id: topic.id,
            title: topic.title.to_s,
            url: Support.topic_url(topic),
            category_id: topic.category_id,
            category_name: topic.category&.name,
            category_slug: topic.category&.slug.presence,
            tags: Support.visible_tag_names(topic, guardian, visible_tag_ids),
            question_excerpt: Support.excerpt_text(question_raw, max_chars: max_excerpt_chars),
            accepted_answer_post_number: answer_post.post_number,
            accepted_answer_url: Support.post_url(topic, answer_post.post_number),
            accepted_answer_author: answer_post.user&.username,
            accepted_answer_excerpt:
              Support.excerpt_text(answer_post.raw, max_chars: max_excerpt_chars),
            accepted_at: accepted_at_val&.iso8601,
            topic_updated_at: topic.updated_at&.iso8601,
            like_count: topic.like_count.to_i,
            views: topic.views.to_i,
          }
        end

        DiscourseMcp::ToolHelpers.text_and_structured(
          results: items,
          meta: {
            query: query,
            category_slug: category_slug.empty? ? nil : category_slug,
            returned: items.length,
            excluded_tag: Support.noindex_tag_name,
          },
        )
      end
    end
  end
end
