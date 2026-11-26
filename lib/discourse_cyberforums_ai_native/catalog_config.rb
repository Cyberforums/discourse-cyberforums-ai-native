# frozen_string_literal: true

require "json"

module DiscourseCyberforumsAiNative
  module CatalogConfig
    DEFAULT_PRODUCTS = {
      "motucloud" => {
        "group_box" => "创作与视觉资产",
        "stage" => "running",
        "official_url" => "https://motucloud.com",
        "ecosite_forums_url" => "https://motucloud.com/forums/",
        "cocobook_books" => %w[motucloud motuicons],
      },
      "windfonts" => {
        "group_box" => "创作与视觉资产",
        "stage" => "running",
        "official_url" => "https://windfonts.com",
        "ecosite_forums_url" => "https://windfonts.com/forums/",
        "cocobook_books" => %w[windfonts],
      },
      "cravatar" => {
        "group_box" => "云服务与基础设施",
        "stage" => "running",
        "official_url" => "https://cravatar.com",
        "ecosite_forums_url" => "https://cravatar.com/forums/",
        "cocobook_books" => %w[cravatar],
      },
      "admincdn" => {
        "group_box" => "云服务与基础设施",
        "stage" => "running",
        "official_url" => "https://admincdn.com",
        "ecosite_forums_url" => "https://admincdn.com/forums/",
        "cocobook_books" => %w[admincdn],
      },
      "deerlogin" => {
        "group_box" => "云服务与基础设施",
        "stage" => "beta",
        "official_url" => "https://deerlogin.com",
        "ecosite_forums_url" => "https://deerlogin.com/forums/",
        "cocobook_books" => %w[deerlogin],
      },
      "feimail" => {
        "group_box" => "云服务与基础设施",
        "stage" => "running",
        "official_url" => "https://feimail.com",
        "ecosite_forums_url" => "https://feimail.com/forums/",
        "cocobook_books" => %w[feimail],
      },
      "yoodefender" => {
        "group_box" => "云服务与基础设施",
        "stage" => "incubating",
        "official_url" => "https://yoodefender.com",
        "ecosite_forums_url" => nil,
        "cocobook_books" => %w[yoodefender],
      },
      "demodns" => {
        "group_box" => "云服务与基础设施",
        "stage" => "incubating",
        "official_url" => "https://groupdns.com",
        "ecosite_forums_url" => nil,
        "cocobook_books" => [],
      },
      "skypanel" => {
        "group_box" => "云服务与基础设施",
        "stage" => "incubating",
        "official_url" => "https://skypanel.com",
        "ecosite_forums_url" => nil,
        "cocobook_books" => [],
      },
      "wenpai-org" => {
        "group_box" => "WordPress 与中文开源生态",
        "stage" => "running",
        "official_url" => "https://wenpai.org",
        "ecosite_forums_url" => "https://wenpai.org/forums/",
        "cocobook_books" => %w[wenpai],
      },
      "wordpress" => {
        "group_box" => "WordPress 与中文开源生态",
        "stage" => "running",
        "official_url" => "https://cn.wordpress.org",
        "ecosite_forums_url" => nil,
        "cocobook_books" => %w[wordpress],
      },
      "wpmultisite" => {
        "group_box" => "WordPress 与中文开源生态",
        "stage" => "running",
        "official_url" => "https://wpmultisite.com",
        "ecosite_forums_url" => "https://wpmultisite.com/forums/",
        "cocobook_books" => %w[wpmultisite],
      },
      "sharecms" => {
        "group_box" => "WordPress 与中文开源生态",
        "stage" => "running",
        "official_url" => "https://sharecms.com",
        "ecosite_forums_url" => "https://sharecms.com/forums/",
        "cocobook_books" => %w[sharecms],
      },
      "wenpai" => {
        "group_box" => "WordPress 与中文开源生态",
        "stage" => "running",
        "official_url" => "https://wenpai.org",
        "ecosite_forums_url" => nil,
        "cocobook_books" => %w[wpmind wpsss wpslug],
      },
      "wapuu" => {
        "group_box" => "WordPress 与中文开源生态",
        "stage" => "running",
        "official_url" => "https://wapuu.cn",
        "ecosite_forums_url" => nil,
        "cocobook_books" => [],
      },
      "cyberforums" => {
        "group_box" => "协作、开发与知识平台",
        "stage" => "running",
        "official_url" => "https://cyberforums.com",
        "ecosite_forums_url" => "https://cyberforums.com/forums/",
        "cocobook_books" => %w[cyberforums],
      },
      "feicode" => {
        "group_box" => "协作、开发与知识平台",
        "stage" => "running",
        "official_url" => "https://feicode.com",
        "ecosite_forums_url" => nil,
        "cocobook_books" => %w[feicode],
      },
      "arkpress" => {
        "group_box" => "协作、开发与知识平台",
        "stage" => "running",
        "official_url" => "https://cocobook.com",
        "ecosite_forums_url" => "https://cocobook.com/forums/",
        "cocobook_books" => %w[cocobook],
      },
      "mudelms" => {
        "group_box" => "协作、开发与知识平台",
        "stage" => "running",
        "official_url" => "https://mudelms.com",
        "ecosite_forums_url" => "https://mudelms.com/forums/",
        "cocobook_books" => %w[mudelms],
      },
      "linuxjoy" => {
        "group_box" => "协作、开发与知识平台",
        "stage" => "running",
        "official_url" => "https://linuxjoy.com",
        "ecosite_forums_url" => nil,
        "cocobook_books" => [],
      },
      "bisheng" => {
        "group_box" => "协作、开发与知识平台",
        "stage" => "incubating",
        "official_url" => "https://bisheng.com",
        "ecosite_forums_url" => nil,
        "cocobook_books" => [],
      },
      "wordyeah" => {
        "group_box" => "协作、开发与知识平台",
        "stage" => "incubating",
        "official_url" => "https://wordyeah.com",
        "ecosite_forums_url" => nil,
        "cocobook_books" => [],
      },
    }.freeze

    module_function

    def overrides
      raw = SiteSetting.cyberforums_ai_native_catalog_json.to_s.strip
      return {} if raw.empty?

      parsed = JSON.parse(raw)
      return {} unless parsed.is_a?(Hash)

      parsed
    rescue JSON::ParserError
      {}
    end

    def metadata_for(category)
      custom = overrides
      slug_key = category.slug.to_s.downcase
      id_key = category.id.to_s

      base = DEFAULT_PRODUCTS[slug_key] || {}
      override = custom[id_key] || custom[slug_key] || {}
      merged = base.merge(override.is_a?(Hash) ? override : {})

      docs_base = SiteSetting.cyberforums_ai_native_cocobook_docs_base_url.to_s.chomp("/")
      books =
        Array(merged["cocobook_books"]).map do |book_slug|
          s = book_slug.to_s.strip
          next if s.empty?

          {
            slug: s,
            url: "#{docs_base}/books/#{s}",
            llms_txt_url: "#{docs_base}/books/#{s}/llms.txt",
            skill_url: "#{docs_base}/books/#{s}/SKILL.md",
          }
        end.compact

      {
        group_box: merged["group_box"],
        stage: merged["stage"] || (category.topic_count.to_i > 0 ? "running" : "incubating"),
        official_url: merged["official_url"],
        ecosite_forums_url: merged["ecosite_forums_url"],
        cocobook_books: books,
      }
    end
  end
end
