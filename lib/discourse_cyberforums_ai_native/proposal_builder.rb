# frozen_string_literal: true

require "cgi"
require "time"

module DiscourseCyberforumsAiNative
  module ProposalBuilder
    DEFAULT_BOOK_SLUG = "cyberforums"
    MAX_QUESTION_CHARS = 4000
    MAX_ANSWER_CHARS = 8000
    MAX_PROPOSAL_HTML_BYTES = 262_144

    # Strips Unicode pictographs / emoji symbols while keeping Chinese, ASCII, and punctuation intact.
    EMOJI_REGEX =
      /[\u{1F300}-\u{1FAFF}\u{2600}-\u{27BF}\u{FE0E}\u{FE0F}\u{200D}\u{1F1E6}-\u{1F1FF}]/u

    REQUIRED_HEADINGS = [
      "## 问题判断",
      "## 根因假设",
      "## 执行步骤",
      "## 回滚方法",
      "## 复查命令与指标",
      "## 风险提示",
      "## 来源与版本",
    ].freeze

    module_function

    def strip_emoji(text)
      text.to_s.gsub(EMOJI_REGEX, "").gsub(/[ \t]{2,}/, " ").strip
    end

    def resolve_target_book_slug(category)
      return DEFAULT_BOOK_SLUG if category.nil?

      meta = CatalogConfig.metadata_for(category)
      first_book = Array(meta[:cocobook_books]).first
      slug = first_book.is_a?(Hash) ? (first_book[:slug] || first_book["slug"]).to_s.strip : ""
      slug.empty? ? DEFAULT_BOOK_SLUG : slug
    end

    def check_eligibility(topic, answer_post: nil)
      return { eligible: false, reason: "topic_not_found", already_synced: false } if topic.nil?

      if topic.respond_to?(:deleted_at) && !topic.deleted_at.nil?
        return { eligible: false, reason: "topic_deleted", already_synced: false }
      end

      if topic.respond_to?(:visible) && !topic.visible
        return { eligible: false, reason: "topic_not_visible", already_synced: false }
      end

      archetype = topic.respond_to?(:archetype) ? topic.archetype.to_s : "regular"
      default_archetype = defined?(Archetype) ? Archetype.default.to_s : "regular"
      if archetype != default_archetype
        return { eligible: false, reason: "private_message_not_allowed", already_synced: false }
      end

      category = topic.respond_to?(:category) ? topic.category : nil
      cat_id = topic.respond_to?(:category_id) ? topic.category_id : category&.id
      if category.nil? || McpTools::Support.excluded_category_id?(cat_id) ||
           (category.respond_to?(:read_restricted) && category.read_restricted)
        return { eligible: false, reason: "private_or_excluded_category", already_synced: false }
      end

      tag_names = extract_tag_names(topic)
      lower_tags = tag_names.map(&:downcase)

      noindex = McpTools::Support.noindex_tag_name.downcase
      if lower_tags.include?(noindex)
        return { eligible: false, reason: "ai_noindex_tagged", already_synced: false }
      end

      synced = McpTools::Support.doc_synced_tag_name.downcase
      if lower_tags.include?(synced)
        return { eligible: false, reason: "already_synced", already_synced: true }
      end

      resolved_answer = answer_post || find_accepted_answer_post(topic)
      if resolved_answer.nil? ||
           (resolved_answer.respond_to?(:deleted_at) && !resolved_answer.deleted_at.nil?) ||
           (resolved_answer.respond_to?(:hidden) && resolved_answer.hidden)
        return { eligible: false, reason: "topic_not_solved", already_synced: false }
      end

      {
        eligible: true,
        reason: "ok",
        already_synced: false,
        answer_post: resolved_answer,
      }
    end

    def build(topic, question_post: nil, answer_post: nil, pat_configured: nil)
      check = check_eligibility(topic, answer_post: answer_post)
      pat_flag =
        if pat_configured.nil?
          !SiteSetting.cyberforums_ai_native_cocobook_pat.to_s.strip.empty?
        else
          !!pat_configured
        end

      proposal_id = extract_proposal_id(topic)
      source_url = topic ? McpTools::Support.topic_url(topic) : ""
      target_book_slug = resolve_target_book_slug(topic&.category)

      unless check[:eligible]
        return {
          eligible: false,
          reason: check[:reason],
          already_synced: check[:already_synced],
          pat_configured: pat_flag,
          target_book_slug: target_book_slug,
          title: "",
          markdown: "",
          redactions: { email: 0, phone: 0, ip: 0, secret: 0, total: 0 },
          source_url: source_url,
          proposal_id: proposal_id,
        }
      end

      resolved_answer = check[:answer_post]
      resolved_question = question_post || find_first_post(topic)

      title_red = Redactor.redact(strip_emoji(topic.title.to_s))
      q_raw = resolved_question ? resolved_question.raw.to_s : ""
      a_raw = resolved_answer.raw.to_s

      q_red = Redactor.redact(strip_emoji(q_raw[0, MAX_QUESTION_CHARS]))
      a_red = Redactor.redact(strip_emoji(a_raw[0, MAX_ANSWER_CHARS]))

      merged_counts = Redactor.merge_counts(title_red[:redactions], q_red[:redactions], a_red[:redactions])
      total_redactions = merged_counts.values.sum

      answer_url = McpTools::Support.post_url(topic, resolved_answer.post_number)
      category_name = topic.category&.name.to_s
      category_slug = topic.category&.slug.to_s
      tags = extract_tag_names(topic)
      tag_summary = tags.empty? ? "无" : tags.join(", ")

      markdown =
        build_seven_section_markdown(
          title: title_red[:text],
          question_text: q_red[:text],
          answer_text: a_red[:text],
          source_url: source_url,
          answer_url: answer_url,
          category_name: category_name,
          category_slug: category_slug,
          tag_summary: tag_summary,
          total_redactions: total_redactions,
          redactions: merged_counts,
        )

      {
        eligible: true,
        reason: "ok",
        already_synced: false,
        pat_configured: pat_flag,
        target_book_slug: target_book_slug,
        title: title_red[:text],
        markdown: markdown,
        redactions: merged_counts.merge(total: total_redactions),
        source_url: source_url,
        proposal_id: proposal_id,
      }
    end

    def build_seven_section_markdown(
      title:,
      question_text:,
      answer_text:,
      source_url:,
      answer_url:,
      category_name:,
      category_slug:,
      tag_summary:,
      total_redactions:,
      redactions:
    )
      q_content = question_text.strip.empty? ? "原帖仅包含标题描述，请审校时补充触发条件与现象。" : question_text.strip
      a_content = answer_text.strip.empty? ? "请根据原帖已采纳回复补充具体操作步骤。" : answer_text.strip
      generated_date = Time.now.utc.strftime("%Y-%m-%d")

      lines = [
        "# #{title}",
        "",
        "## 问题判断",
        "",
        "所属板块：#{category_name}（`#{category_slug}`），相关标签：`#{tag_summary}`。",
        "",
        q_content,
        "",
        "## 根因假设",
        "",
        "基于社区已采纳解决方案，本问题通常与配置项不一致、环境依赖版本差异或缓存状态未刷新有关。审校发布前请结合下方执行步骤核实精确根因。",
        "",
        "## 执行步骤",
        "",
        a_content,
        "",
        "## 回滚方法",
        "",
        "- 执行变更前请先备份受影响的配置文件、插件设置或数据库记录。",
        "- 如变更后出现异常，恢复修改前的配置或回退到变更前版本，并重新加载对应服务或缓存。",
        "",
        "## 复查命令与指标",
        "",
        "- 复现原问题触发路径，确认错误提示已消除且核心业务功能正常响应。",
        "- 检查站点日志、浏览器控制台或接口返回状态码，确认无新增报错。",
        "",
        "## 风险提示",
        "",
        "- 本草稿已由系统自动脱敏（累计脱敏 #{total_redactions} 处：邮箱 #{redactions[:email]}、手机号 #{redactions[:phone]}、IP #{redactions[:ip]}、密钥 #{redactions[:secret]}）。",
        "- 所有提案固定以 `auto_apply=false` 进入酷可文档人工 Diff 审核队列，发布前请再次核查是否存在残留的域名、账号或内部配置。",
        "",
        "## 来源与版本",
        "",
        "- 来源社区帖：[#{source_url}](#{source_url})",
        "- 已采纳答案：[#{answer_url}](#{answer_url})",
        "- 提炼日期：#{generated_date}",
        "- 生成方式：Cyberforums AI Native 知识飞轮（需人工审校发布）",
      ]

      lines.join("\n")
    end

    def markdown_to_safe_html(markdown, title: nil)
      raw = markdown.to_s.gsub(/\r\n?/, "\n")
      lines = raw.split("\n")
      parts = []
      in_code = false
      code_lines = []
      list_items = []

      flush_list = lambda do
        unless list_items.empty?
          parts << "<ul>\n#{list_items.join("\n")}\n</ul>"
          list_items = []
        end
      end

      lines.each do |line|
        if line.strip.start_with?("```")
          flush_list.call
          if in_code
            parts << "<pre><code>#{CGI.escapeHTML(code_lines.join("\n"))}</code></pre>"
            code_lines = []
            in_code = false
          else
            in_code = true
          end
          next
        end

        if in_code
          code_lines << line
          next
        end

        stripped = line.strip
        if stripped.empty?
          flush_list.call
          next
        end

        if (m = stripped.match(/\A(\#{1,3})\s+(.+)\z/))
          flush_list.call
          level = m[1].length
          parts << "<h#{level}>#{format_inline(m[2])}</h#{level}>"
        elsif stripped.start_with?("> ")
          flush_list.call
          parts << "<blockquote><p>#{format_inline(stripped[2..-1])}</p></blockquote>"
        elsif (m = stripped.match(/\A[-*]\s+(.+)\z/))
          list_items << "<li>#{format_inline(m[1])}</li>"
        else
          flush_list.call
          parts << "<p>#{format_inline(stripped)}</p>"
        end
      end

      if in_code && !code_lines.empty?
        parts << "<pre><code>#{CGI.escapeHTML(code_lines.join("\n"))}</code></pre>"
      end
      flush_list.call

      if parts.empty? && title && !title.to_s.strip.empty?
        parts << "<h1>#{CGI.escapeHTML(title.to_s.strip)}</h1>"
      end

      html = parts.join("\n")
      if html.bytesize > MAX_PROPOSAL_HTML_BYTES
        raise ArgumentError, "Generated proposal HTML exceeds #{MAX_PROPOSAL_HTML_BYTES} bytes limit"
      end

      html
    end

    def format_inline(text)
      escaped = CGI.escapeHTML(text.to_s)
      escaped =
        escaped.gsub(/\[([^\]]+)\]\((https?:\/\/[^\s)]+)\)/) do
          label = Regexp.last_match(1)
          href = Regexp.last_match(2)
          "<a href=\"#{href}\">#{label}</a>"
        end
      escaped.gsub(/`([^`]+)`/, "<code>\\1</code>")
    end
    private_class_method :format_inline

    def extract_tag_names(topic)
      return [] unless topic.respond_to?(:tags)

      Array(topic.tags).map { |t| t.respond_to?(:name) ? t.name.to_s : t.to_s }.reject(&:empty?)
    end
    private_class_method :extract_tag_names

    def extract_proposal_id(topic)
      return nil unless topic && topic.respond_to?(:custom_fields)

      val = topic.custom_fields["cocobook_proposal_id"]
      val.to_s.strip.empty? ? nil : val.to_s.strip
    end
    private_class_method :extract_proposal_id

    def find_first_post(topic)
      return nil unless defined?(Post) && Post.respond_to?(:find_by)

      Post.find_by(topic_id: topic.id, post_number: 1, deleted_at: nil)
    end
    private_class_method :find_first_post

    def find_accepted_answer_post(topic)
      return nil unless defined?(DiscourseSolved::SolvedTopic) &&
                        DiscourseSolved::SolvedTopic.respond_to?(:find_by) &&
                        SiteSetting.try(:solved_enabled)

      solved_topic = DiscourseSolved::SolvedTopic.find_by(topic_id: topic.id)
      return nil if solved_topic.nil?

      answer_post_id =
        if defined?(DiscourseSolved::TopicAnswer)
          DiscourseSolved::TopicAnswer.where(solved_topic_id: solved_topic.id).order(:created_at).pick(:answer_post_id)
        elsif solved_topic.respond_to?(:answer_post_id)
          solved_topic.answer_post_id
        end
      return nil if answer_post_id.nil?

      Post.find_by(id: answer_post_id, deleted_at: nil, hidden: false)
    end
    private_class_method :find_accepted_answer_post
  end
end
