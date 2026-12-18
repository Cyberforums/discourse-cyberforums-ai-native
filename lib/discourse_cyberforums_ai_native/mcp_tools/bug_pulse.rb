# frozen_string_literal: true

require "set"

module DiscourseCyberforumsAiNative
  module McpTools
    class BugPulse
      REQUIRED_SCOPES = [DiscourseCyberforumsAiNative::DOC_CANDIDATES_SCOPE].freeze
      MAX_DAYS = 90
      MAX_UNANSWERED_HOURS = 168
      MAX_LIMIT = 30
      MAX_TOPICS_SCAN = 1000
      TOP_TAGS_LIMIT = 10
      BUG_TAG = "bug"
      RESOLVED_TAG = "status-resolved"

      SUMMARY_SCHEMA =
        DiscourseMcp::OutputSchema.object(
          total_bugs: DiscourseMcp::OutputSchema::INTEGER,
          resolved_bugs: DiscourseMcp::OutputSchema::INTEGER,
          open_bugs: DiscourseMcp::OutputSchema::INTEGER,
          unanswered_over_threshold: DiscourseMcp::OutputSchema::INTEGER,
        )

      CATEGORY_STATS_SCHEMA =
        DiscourseMcp::OutputSchema.object(
          category_id: DiscourseMcp::OutputSchema::INTEGER_OR_NULL,
          category_name: DiscourseMcp::OutputSchema::STRING_OR_NULL,
          category_slug: DiscourseMcp::OutputSchema::STRING_OR_NULL,
          total_bugs: DiscourseMcp::OutputSchema::INTEGER,
          resolved_bugs: DiscourseMcp::OutputSchema::INTEGER,
          open_bugs: DiscourseMcp::OutputSchema::INTEGER,
          unanswered_over_threshold: DiscourseMcp::OutputSchema::INTEGER,
        )

      UNANSWERED_BUG_SCHEMA =
        DiscourseMcp::OutputSchema.object(
          topic_id: DiscourseMcp::OutputSchema::INTEGER,
          title: DiscourseMcp::OutputSchema::STRING,
          url: DiscourseMcp::OutputSchema::STRING,
          category_slug: DiscourseMcp::OutputSchema::STRING_OR_NULL,
          author: DiscourseMcp::OutputSchema::STRING_OR_NULL,
          tags: DiscourseMcp::OutputSchema::STRING_ARRAY,
          created_at: DiscourseMcp::OutputSchema::STRING_OR_NULL,
          hours_unanswered: DiscourseMcp::OutputSchema::INTEGER,
        )

      TAG_FREQ_SCHEMA =
        DiscourseMcp::OutputSchema.object(
          tag: DiscourseMcp::OutputSchema::STRING,
          count: DiscourseMcp::OutputSchema::INTEGER,
        )

      OUTPUT_SCHEMA =
        DiscourseMcp::OutputSchema.object(
          summary: SUMMARY_SCHEMA,
          by_category: {
            type: "array",
            items: CATEGORY_STATS_SCHEMA,
          },
          unanswered_bugs: {
            type: "array",
            items: UNANSWERED_BUG_SCHEMA,
          },
          top_cooccurring_tags: {
            type: "array",
            items: TAG_FREQ_SCHEMA,
          },
          meta: DiscourseMcp::OutputSchema.object(
            category_slug: DiscourseMcp::OutputSchema::STRING_OR_NULL,
            days: DiscourseMcp::OutputSchema::INTEGER,
            unanswered_hours: DiscourseMcp::OutputSchema::INTEGER,
            excluded_tag: DiscourseMcp::OutputSchema::STRING,
            truncated: DiscourseMcp::OutputSchema::BOOLEAN,
            generated_at: DiscourseMcp::OutputSchema::STRING,
          ),
        )

      def self.call(arguments:, request_context:)
        guardian = request_context.guardian
        Support.ensure_doc_candidates_access!(guardian)

        category_slug = arguments["category_slug"].to_s.strip
        days = [[arguments.fetch("days", 30).to_i, 1].max, MAX_DAYS].min
        unanswered_hours = [[arguments.fetch("unanswered_hours", 12).to_i, 1].max, MAX_UNANSWERED_HOURS].min
        limit = [[arguments.fetch("limit", 15).to_i, 1].max, MAX_LIMIT].min

        now = Time.now.utc
        since = days.days.ago

        scope =
          Support
            .public_listable_topics_scope(guardian)
            .where("topics.created_at >= ?", since)
            .joins(
              "INNER JOIN topic_tags bug_tt ON bug_tt.topic_id = topics.id " \
                "INNER JOIN tags bug_t ON bug_t.id = bug_tt.tag_id AND LOWER(bug_t.name) = '#{BUG_TAG}'",
            )

        unless category_slug.empty?
          allowed_cat_ids = Support.resolve_public_category_ids(guardian, category_slug)
          scope = scope.where(category_id: allowed_cat_ids)
        end

        raw_topics =
          scope
            .includes(:category, :tags, :user)
            .distinct
            .order("topics.created_at DESC")
            .limit(MAX_TOPICS_SCAN)
            .to_a
        truncated = raw_topics.length >= MAX_TOPICS_SCAN
        visible_topics = raw_topics.select { |t| guardian.can_see?(t) }

        solved_topic_ids = fetch_solved_topic_ids(visible_topics.map(&:id))

        visible_tag_ids =
          if defined?(DiscourseMcp::ToolHelpers) &&
               DiscourseMcp::ToolHelpers.respond_to?(:visible_tag_ids)
            DiscourseMcp::ToolHelpers.visible_tag_ids(visible_topics, guardian)
          else
            nil
          end

        aggregated =
          aggregate_topics(
            visible_topics,
            solved_topic_ids: solved_topic_ids,
            now: now,
            unanswered_hours: unanswered_hours,
            limit: limit,
            guardian: guardian,
            visible_tag_ids: visible_tag_ids,
          )

        DiscourseMcp::ToolHelpers.text_and_structured(
          summary: aggregated[:summary],
          by_category: aggregated[:by_category],
          unanswered_bugs: aggregated[:unanswered_bugs],
          top_cooccurring_tags: aggregated[:top_cooccurring_tags],
          meta: {
            category_slug: category_slug.empty? ? nil : category_slug,
            days: days,
            unanswered_hours: unanswered_hours,
            excluded_tag: Support.noindex_tag_name,
            truncated: truncated,
            generated_at: now.iso8601,
          },
        )
      end

      def self.aggregate_topics(
        topics,
        solved_topic_ids:,
        now:,
        unanswered_hours:,
        limit:,
        guardian:,
        visible_tag_ids: nil
      )
        solved_set = solved_topic_ids.is_a?(Set) ? solved_topic_ids : Set.new(Array(solved_topic_ids))
        cutoff = now - (unanswered_hours * 3600)

        summary = {
          total_bugs: 0,
          resolved_bugs: 0,
          open_bugs: 0,
          unanswered_over_threshold: 0,
        }
        by_cat = {}
        unanswered_candidates = []
        co_tags = Hash.new(0)

        topics.each do |topic|
          tags = Support.visible_tag_names(topic, guardian, visible_tag_ids)
          lower_tags = tags.map(&:downcase)

          resolved = solved_set.include?(topic.id) || lower_tags.include?(RESOLVED_TAG)
          created_at = topic.created_at
          unanswered = !resolved && topic.posts_count.to_i <= 1 && !created_at.nil? && created_at <= cutoff

          summary[:total_bugs] += 1
          if resolved
            summary[:resolved_bugs] += 1
          else
            summary[:open_bugs] += 1
          end
          summary[:unanswered_over_threshold] += 1 if unanswered

          cat_id = topic.category_id
          cat_entry =
            (by_cat[cat_id] ||= {
              category_id: cat_id,
              category_name: topic.category&.name.presence,
              category_slug: topic.category&.slug.presence,
              total_bugs: 0,
              resolved_bugs: 0,
              open_bugs: 0,
              unanswered_over_threshold: 0,
            })

          cat_entry[:total_bugs] += 1
          if resolved
            cat_entry[:resolved_bugs] += 1
          else
            cat_entry[:open_bugs] += 1
          end
          cat_entry[:unanswered_over_threshold] += 1 if unanswered

          tags.each do |tag_name|
            next if tag_name.downcase == BUG_TAG

            co_tags[tag_name] += 1
          end

          next unless unanswered

          hours_elapsed = [((now - created_at) / 3600.0).floor, unanswered_hours].max
          unanswered_candidates << {
            sort_time: created_at.to_i,
            topic_id: topic.id,
            payload: {
              topic_id: topic.id,
              title: topic.title.to_s,
              url: Support.topic_url(topic),
              category_slug: topic.category&.slug.presence,
              author: topic.user&.username.presence,
              tags: tags,
              created_at: created_at.iso8601,
              hours_unanswered: hours_elapsed,
            },
          }
        end

        sorted_categories =
          by_cat.values.sort_by { |c| [-c[:open_bugs], -c[:total_bugs], c[:category_id].to_i] }

        oldest_unanswered =
          unanswered_candidates
            .sort_by { |entry| [entry[:sort_time], entry[:topic_id]] }
            .first(limit)
            .map { |entry| entry[:payload] }

        top_tags =
          co_tags
            .sort_by { |tag, count| [-count, tag.downcase] }
            .first(TOP_TAGS_LIMIT)
            .map { |tag, count| { tag: tag, count: count } }

        {
          summary: summary,
          by_category: sorted_categories,
          unanswered_bugs: oldest_unanswered,
          top_cooccurring_tags: top_tags,
        }
      end

      def self.fetch_solved_topic_ids(topic_ids)
        return Set.new if topic_ids.empty?
        return Set.new unless defined?(DiscourseSolved::SolvedTopic) && SiteSetting.try(:solved_enabled)

        Set.new(DiscourseSolved::SolvedTopic.where(topic_id: topic_ids).pluck(:topic_id))
      rescue StandardError
        Set.new
      end
      private_class_method :fetch_solved_topic_ids
    end
  end
end
