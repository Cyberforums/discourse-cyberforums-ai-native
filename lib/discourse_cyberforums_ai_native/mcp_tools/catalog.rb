# frozen_string_literal: true

module DiscourseCyberforumsAiNative
  module McpTools
    class Catalog
      REQUIRED_SCOPES = [DiscourseMcp::Scopes::CONTENT_READ].freeze

      BOOK_SCHEMA =
        DiscourseMcp::OutputSchema.object(
          slug: DiscourseMcp::OutputSchema::STRING,
          url: DiscourseMcp::OutputSchema::STRING,
          llms_txt_url: DiscourseMcp::OutputSchema::STRING,
          skill_url: DiscourseMcp::OutputSchema::STRING,
        )

      CATEGORY_SCHEMA =
        DiscourseMcp::OutputSchema.object(
          id: DiscourseMcp::OutputSchema::INTEGER,
          name: DiscourseMcp::OutputSchema::STRING,
          slug: DiscourseMcp::OutputSchema::STRING,
          parent_category_id: DiscourseMcp::OutputSchema::INTEGER_OR_NULL,
          parent_slug: DiscourseMcp::OutputSchema::STRING_OR_NULL,
          url: DiscourseMcp::OutputSchema::STRING,
          solved_filter_url: DiscourseMcp::OutputSchema::STRING,
          description: DiscourseMcp::OutputSchema::STRING_OR_NULL,
          topic_count: DiscourseMcp::OutputSchema::INTEGER,
          solved_count: DiscourseMcp::OutputSchema::INTEGER,
          group_box: DiscourseMcp::OutputSchema::STRING_OR_NULL,
          stage: DiscourseMcp::OutputSchema::STRING,
          official_url: DiscourseMcp::OutputSchema::STRING_OR_NULL,
          ecosite_forums_url: DiscourseMcp::OutputSchema::STRING_OR_NULL,
          cocobook_books: {
            type: "array",
            items: BOOK_SCHEMA,
          },
        )

      OUTPUT_SCHEMA =
        DiscourseMcp::OutputSchema.object(
          categories: {
            type: "array",
            items: CATEGORY_SCHEMA,
          },
          meta: DiscourseMcp::OutputSchema.object(
            total_categories: DiscourseMcp::OutputSchema::INTEGER,
            total_solved_topics: DiscourseMcp::OutputSchema::INTEGER,
            cocobook_mcp_url: DiscourseMcp::OutputSchema::STRING,
            generated_at: DiscourseMcp::OutputSchema::STRING,
          ),
        )

      def self.call(arguments:, request_context:)
        guardian = request_context.guardian
        parent_slug = arguments["parent_slug"].to_s.strip
        include_subcategories = arguments.fetch("include_subcategories", true)
        include_empty = arguments.fetch("include_empty", true)

        base_cats = Support.public_categories_scope(guardian).order(:position, :id).to_a
        cats_by_id = base_cats.each_with_object({}) { |c, h| h[c.id] = c }

        filtered =
          if !parent_slug.empty?
            parent = base_cats.find { |c| c.slug.to_s.casecmp?(parent_slug) }
            if parent.nil?
              raise DiscourseMcp::ToolError,
                    I18n.t("cyberforums_ai_native.errors.category_not_found")
            end

            base_cats.select { |c| c.id == parent.id || c.parent_category_id == parent.id }
          elsif include_subcategories
            base_cats
          else
            base_cats.select { |c| c.parent_category_id.nil? }
          end

        unless include_empty
          filtered = filtered.select { |c| c.topic_count.to_i > 0 }
        end

        solved_counts = solved_counts_by_category(guardian, filtered.map(&:id))
        base_url = Discourse.base_url.to_s.chomp("/")

        items =
          filtered.map do |cat|
            parent = cat.parent_category_id ? cats_by_id[cat.parent_category_id] : nil
            meta = CatalogConfig.metadata_for(cat)
            {
              id: cat.id,
              name: cat.name.to_s,
              slug: cat.slug.to_s,
              parent_category_id: cat.parent_category_id,
              parent_slug: parent&.slug.presence,
              url: Support.category_url(cat, parent_slug: parent&.slug),
              solved_filter_url:
                "#{base_url}/search?q=category%3A#{cat.id}%20status%3Asolved%20-tags%3A#{Support.noindex_tag_name}",
              description: cat.description_text.presence,
              topic_count: cat.topic_count.to_i,
              solved_count: solved_counts.fetch(cat.id, 0),
              group_box: meta[:group_box],
              stage: meta[:stage],
              official_url: meta[:official_url],
              ecosite_forums_url: meta[:ecosite_forums_url],
              cocobook_books: meta[:cocobook_books],
            }
          end

        DiscourseMcp::ToolHelpers.text_and_structured(
          categories: items,
          meta: {
            total_categories: items.length,
            total_solved_topics: items.sum { |c| c[:solved_count] },
            cocobook_mcp_url: SiteSetting.cyberforums_ai_native_cocobook_mcp_url.to_s,
            generated_at: Time.now.utc.iso8601,
          },
        )
      end

      def self.solved_counts_by_category(guardian, category_ids)
        return {} if category_ids.empty?
        return {} unless defined?(DiscourseSolved::SolvedTopic) && SiteSetting.try(:solved_enabled)

        Support
          .public_listable_topics_scope(guardian)
          .where(category_id: category_ids)
          .joins(
            "INNER JOIN discourse_solved_solved_topics dsst ON dsst.topic_id = topics.id",
          )
          .group(:category_id)
          .count
      end
      private_class_method :solved_counts_by_category
    end
  end
end
