# frozen_string_literal: true

module DiscourseCyberforumsAiNative
  module McpTools
    class DocCandidates
      REQUIRED_SCOPES = [DiscourseCyberforumsAiNative::DOC_CANDIDATES_SCOPE].freeze

      SOLVED_CANDIDATE_SCHEMA =
        DiscourseMcp::OutputSchema.object(
          topic_id: DiscourseMcp::OutputSchema::INTEGER,
          title: DiscourseMcp::OutputSchema::STRING,
          url: DiscourseMcp::OutputSchema::STRING,
          category_id: DiscourseMcp::OutputSchema::INTEGER_OR_NULL,
          category_slug: DiscourseMcp::OutputSchema::STRING_OR_NULL,
          tags: DiscourseMcp::OutputSchema::STRING_ARRAY,
          explicit_candidate: DiscourseMcp::OutputSchema::BOOLEAN,
          like_count: DiscourseMcp::OutputSchema::INTEGER,
          views: DiscourseMcp::OutputSchema::INTEGER,
          accepted_answer_url: DiscourseMcp::OutputSchema::STRING_OR_NULL,
          accepted_at: DiscourseMcp::OutputSchema::STRING_OR_NULL,
          suggested_cocobook_books: DiscourseMcp::OutputSchema::STRING_ARRAY,
        )

      ZERO_HIT_SCHEMA =
        DiscourseMcp::OutputSchema.object(
          term: DiscourseMcp::OutputSchema::STRING,
          search_count: DiscourseMcp::OutputSchema::INTEGER,
          unique_searchers: DiscourseMcp::OutputSchema::INTEGER,
          last_searched_at: DiscourseMcp::OutputSchema::STRING_OR_NULL,
        )

      OUTPUT_SCHEMA =
        DiscourseMcp::OutputSchema.object(
          solved_candidates: {
            type: "array",
            items: SOLVED_CANDIDATE_SCHEMA,
          },
          zero_hit_queries: {
            type: "array",
            items: ZERO_HIT_SCHEMA,
          },
          meta: DiscourseMcp::OutputSchema.object(
            days: DiscourseMcp::OutputSchema::INTEGER,
            excluded_tags: DiscourseMcp::OutputSchema::STRING_ARRAY,
            noise_patterns_count: DiscourseMcp::OutputSchema::INTEGER,
            generated_at: DiscourseMcp::OutputSchema::STRING,
          ),
        )

      def self.call(arguments:, request_context:)
        guardian = request_context.guardian
        Support.ensure_doc_candidates_access!(guardian)

        days = [[arguments.fetch("days", 30).to_i, 1].max, 365].min
        solved_limit = [[arguments.fetch("solved_limit", 15).to_i, 1].max, 50].min
        zero_hit_limit = [[arguments.fetch("zero_hit_limit", 20).to_i, 1].max, 50].min
        min_zero_hit_count = [[arguments.fetch("min_zero_hit_count", 2).to_i, 1].max, 100].min

        since = days.days.ago
        excluded_tags = [Support.noindex_tag_name, Support.doc_synced_tag_name].uniq
        noise_patterns = Support.compiled_noise_patterns

        solved_candidates =
          fetch_solved_candidates(
            guardian: guardian,
            since: since,
            limit: solved_limit,
            excluded_tags: excluded_tags,
          )

        zero_hit_queries =
          fetch_zero_hit_queries(
            since: since,
            limit: zero_hit_limit,
            min_count: min_zero_hit_count,
            noise_patterns: noise_patterns,
          )

        DiscourseMcp::ToolHelpers.text_and_structured(
          solved_candidates: solved_candidates,
          zero_hit_queries: zero_hit_queries,
          meta: {
            days: days,
            excluded_tags: excluded_tags,
            noise_patterns_count: noise_patterns.length,
            generated_at: Time.now.utc.iso8601,
          },
        )
      end

      def self.fetch_solved_candidates(guardian:, since:, limit:, excluded_tags:)
        return [] unless defined?(DiscourseSolved::SolvedTopic) && SiteSetting.try(:solved_enabled)

        candidate_tag = Support.doc_candidate_tag_name.downcase
        topics =
          Support
            .public_listable_topics_scope(guardian, exclude_tags: excluded_tags)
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
            .where("dsst.created_at >= ? OR topics.updated_at >= ?", since, since)
            .includes(:category, :tags)
            .select(
              "topics.*",
              "answer_posts.post_number AS solved_post_number",
              "dsta.created_at AS solved_accepted_at",
            )
            .order("topics.like_count DESC, topics.views DESC, dsst.created_at DESC")
            .limit(limit * 3)
            .to_a

        seen = {}
        unique_topics =
          topics.select do |t|
            next false if seen[t.id] || !guardian.can_see?(t)
            seen[t.id] = true
          end

        visible_tag_ids =
          if defined?(DiscourseMcp::ToolHelpers) &&
               DiscourseMcp::ToolHelpers.respond_to?(:visible_tag_ids)
            DiscourseMcp::ToolHelpers.visible_tag_ids(unique_topics, guardian)
          else
            nil
          end

        visible_tags_by_topic_id =
          unique_topics.each_with_object({}) do |t, map|
            map[t.id] = Support.visible_tag_names(t, guardian, visible_tag_ids)
          end

        ranked =
          unique_topics.sort_by do |t|
            explicit =
              visible_tags_by_topic_id[t.id].any? { |name| name.downcase == candidate_tag } ? 0 : 1
            [explicit, -t.like_count.to_i, -t.views.to_i]
          end

        ranked.first(limit).map do |topic|
          tag_names = visible_tags_by_topic_id[topic.id]
          post_num = topic.read_attribute(:solved_post_number)
          accepted_at = topic.read_attribute(:solved_accepted_at)
          cat_meta = topic.category ? CatalogConfig.metadata_for(topic.category) : {}
          book_slugs = Array(cat_meta[:cocobook_books]).map { |b| b[:slug] }

          {
            topic_id: topic.id,
            title: topic.title.to_s,
            url: Support.topic_url(topic),
            category_id: topic.category_id,
            category_slug: topic.category&.slug.presence,
            tags: tag_names,
            explicit_candidate: tag_names.any? { |n| n.downcase == candidate_tag },
            like_count: topic.like_count.to_i,
            views: topic.views.to_i,
            accepted_answer_url: post_num ? Support.post_url(topic, post_num) : nil,
            accepted_at: accepted_at&.iso8601,
            suggested_cocobook_books: book_slugs,
          }
        end
      end
      private_class_method :fetch_solved_candidates

      def self.fetch_zero_hit_queries(since:, limit:, min_count:, noise_patterns:)
        rows =
          SearchLog
            .where("created_at >= ?", since)
            .where(crawler: false, likely_crawler: false)
            .where(search_result_id: nil)
            .group("LOWER(TRIM(term))")
            .having("COUNT(*) >= ?", min_count)
            .order(Arel.sql("COUNT(*) DESC, MAX(created_at) DESC"))
            .limit(limit * 4)
            .pluck(
              Arel.sql("LOWER(TRIM(term))"),
              Arel.sql("COUNT(*)"),
              Arel.sql("COUNT(DISTINCT COALESCE(user_id::text, session_id, ip_address::text))"),
              Arel.sql("MAX(created_at)"),
            )

        filtered = []
        rows.each do |term, count, uniq_searchers, last_at|
          break if filtered.length >= limit
          next if Support.noise_search_term?(term, noise_patterns)

          filtered << {
            term: term.to_s,
            search_count: count.to_i,
            unique_searchers: uniq_searchers.to_i,
            last_searched_at: last_at&.iso8601,
          }
        end
        filtered
      end
      private_class_method :fetch_zero_hit_queries
    end
  end
end
