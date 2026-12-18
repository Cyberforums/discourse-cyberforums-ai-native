# frozen_string_literal: true

module DiscourseCyberforumsAiNative
  module McpTools
    class TopVotedRequests
      REQUIRED_SCOPES = [DiscourseCyberforumsAiNative::DOC_CANDIDATES_SCOPE].freeze
      MAX_LIMIT = 30
      MAX_DAYS = 365
      EXCERPT_CHARS = 300
      RESOLVED_TAG = "status-resolved"
      VOTE_TABLE = "discourse_voting_topic_vote_count"

      ITEM_SCHEMA =
        DiscourseMcp::OutputSchema.object(
          topic_id: DiscourseMcp::OutputSchema::INTEGER,
          title: DiscourseMcp::OutputSchema::STRING,
          url: DiscourseMcp::OutputSchema::STRING,
          category_slug: DiscourseMcp::OutputSchema::STRING_OR_NULL,
          votes: DiscourseMcp::OutputSchema::INTEGER,
          status_tag: DiscourseMcp::OutputSchema::STRING_OR_NULL,
          tags: DiscourseMcp::OutputSchema::STRING_ARRAY,
          author: DiscourseMcp::OutputSchema::STRING_OR_NULL,
          reply_count: DiscourseMcp::OutputSchema::INTEGER,
          created_at: DiscourseMcp::OutputSchema::STRING_OR_NULL,
          excerpt: DiscourseMcp::OutputSchema::STRING,
        )

      OUTPUT_SCHEMA =
        DiscourseMcp::OutputSchema.object(
          requests: {
            type: "array",
            items: ITEM_SCHEMA,
          },
          meta: DiscourseMcp::OutputSchema.object(
            category_slug: DiscourseMcp::OutputSchema::STRING_OR_NULL,
            days: DiscourseMcp::OutputSchema::INTEGER,
            include_resolved: DiscourseMcp::OutputSchema::BOOLEAN,
            vote_source: DiscourseMcp::OutputSchema::STRING,
            returned: DiscourseMcp::OutputSchema::INTEGER,
            excluded_tags: DiscourseMcp::OutputSchema::STRING_ARRAY,
            generated_at: DiscourseMcp::OutputSchema::STRING,
          ),
        )

      def self.call(arguments:, request_context:)
        guardian = request_context.guardian
        Support.ensure_doc_candidates_access!(guardian)

        category_slug = arguments["category_slug"].to_s.strip
        days = [[arguments.fetch("days", 90).to_i, 1].max, MAX_DAYS].min
        limit = [[arguments.fetch("limit", 15).to_i, 1].max, MAX_LIMIT].min
        include_resolved = !!arguments.fetch("include_resolved", false)

        excluded_tags = [Support.noindex_tag_name]
        excluded_tags << RESOLVED_TAG unless include_resolved
        excluded_tags.uniq!

        since = days.days.ago
        scope =
          Support
            .public_listable_topics_scope(guardian, exclude_tags: excluded_tags)
            .where("topics.created_at >= ?", since)

        unless category_slug.empty?
          allowed_cat_ids = Support.resolve_public_category_ids(guardian, category_slug)
          scope = scope.where(category_id: allowed_cat_ids)
        end

        vote_col = topic_voting_column
        vote_source = vote_col ? "topic_voting" : "likes_fallback"

        topics =
          if vote_col
            scope
              .joins("LEFT JOIN #{VOTE_TABLE} dvtc ON dvtc.topic_id = topics.id")
              .includes(:category, :tags, :user)
              .select("topics.*, COALESCE(dvtc.#{vote_col}, 0) AS resolved_vote_count")
              .order(
                Arel.sql(
                  "COALESCE(dvtc.#{vote_col}, 0) DESC, topics.like_count DESC, topics.created_at DESC",
                ),
              )
              .limit(limit * 2)
              .to_a
          else
            scope
              .includes(:category, :tags, :user)
              .order("topics.like_count DESC, topics.views DESC, topics.created_at DESC")
              .limit(limit * 2)
              .to_a
          end

        visible_topics = topics.select { |t| guardian.can_see?(t) }.first(limit)

        first_posts_by_topic_id =
          if visible_topics.empty?
            {}
          else
            Post
              .where(topic_id: visible_topics.map(&:id), post_number: 1, deleted_at: nil)
              .each_with_object({}) { |p, h| h[p.topic_id] = p }
          end

        visible_tag_ids =
          if defined?(DiscourseMcp::ToolHelpers) &&
               DiscourseMcp::ToolHelpers.respond_to?(:visible_tag_ids)
            DiscourseMcp::ToolHelpers.visible_tag_ids(visible_topics, guardian)
          else
            nil
          end

        items =
          build_items(
            visible_topics,
            guardian: guardian,
            vote_source: vote_source,
            first_posts_by_topic_id: first_posts_by_topic_id,
            visible_tag_ids: visible_tag_ids,
          )

        DiscourseMcp::ToolHelpers.text_and_structured(
          requests: items,
          meta: {
            category_slug: category_slug.empty? ? nil : category_slug,
            days: days,
            include_resolved: include_resolved,
            vote_source: vote_source,
            returned: items.length,
            excluded_tags: excluded_tags,
            generated_at: Time.now.utc.iso8601,
          },
        )
      end

      def self.topic_voting_column
        return nil unless defined?(ActiveRecord::Base) && ActiveRecord::Base.respond_to?(:connection)

        conn = ActiveRecord::Base.connection
        return nil unless conn.data_source_exists?(VOTE_TABLE)

        cols = conn.columns(VOTE_TABLE).map(&:name)
        return "votes_count" if cols.include?("votes_count")
        return "vote_count" if cols.include?("vote_count")

        nil
      rescue StandardError
        nil
      end

      def self.extract_status_tag(tag_names)
        Array(tag_names).find { |name| name.to_s.downcase.start_with?("status-") }
      end

      def self.build_items(
        topics,
        guardian:,
        vote_source:,
        first_posts_by_topic_id: {},
        visible_tag_ids: nil
      )
        topics.map do |topic|
          tags = Support.visible_tag_names(topic, guardian, visible_tag_ids)
          first_post = first_posts_by_topic_id[topic.id]
          raw =
            if first_post && (!guardian.respond_to?(:can_see?) || guardian.can_see?(first_post))
              first_post.raw.to_s
            else
              ""
            end

          votes =
            if vote_source == "topic_voting"
              if topic.respond_to?(:read_attribute)
                topic.read_attribute(:resolved_vote_count).to_i
              elsif topic.respond_to?(:resolved_vote_count)
                topic.resolved_vote_count.to_i
              else
                topic.like_count.to_i
              end
            else
              topic.like_count.to_i
            end

          {
            topic_id: topic.id,
            title: topic.title.to_s,
            url: Support.topic_url(topic),
            category_slug: topic.category&.slug.presence,
            votes: votes,
            status_tag: extract_status_tag(tags),
            tags: tags,
            author: topic.user&.username.presence,
            reply_count: [topic.posts_count.to_i - 1, 0].max,
            created_at: topic.created_at&.iso8601,
            excerpt: Support.excerpt_text(raw, max_chars: EXCERPT_CHARS),
          }
        end
      end
    end
  end
end
