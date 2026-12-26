/**
 * 紳士漫畫 (Wnacg) - Venera / MyDouyin ComicSource Plugin
 * Site: https://www.wnacg.com/
 * Features:
 *   - Explore tabs: 最新更新, 本週排行, 今日排行, 本月排行, 首頁精選
 *   - Full category browsing (同人誌 / 單行本 / 雜誌短篇 / CG畫集 / AI圖集 / 3D漫畫 / Cosplay / 排行 / 標籤)
 *   - Search with sort options (最新 / 今日 / 本週 / 本月 / 今年) + direct AID / URL lookup
 *   - Single-album & multi-chapter Series (合集) support with paginated chapter loading
 *   - Gallery image parser preserving signed ?verify=... tokens & filtering promo images
 *   - Clickable tags (onClickTag -> tag listing / category / search), similar recommendations
 *   - Mirror domain switching & custom domain setting + WebView login / Cloudflare cookie support
 */

class WnacgSource extends ComicSource {
  name = "紳士漫畫";
  key = "wnacg";
  version = "1.0.0";
  minAppVersion = "1.0.0";
  url = "https://raw.githubusercontent.com/HDZ123321/MyDouyin/main/plugins/comic/wnacg.js";
  description = "紳士漫畫 (wnacg.com) 漫源：支援最新更新、熱度排行、全分類、搜尋排序、標籤跳轉、單本與合集多話閱讀。";

  baseUrl = "https://www.wnacg.com";
  mirrorOrigins = [
    "https://www.wnacg.com",
    "https://www.wnacg.ru",
    "https://www.wnacg.org",
    "https://www.wnacg01.cc",
    "https://www.wnacg02.cc",
  ];
  _activeOrigin = "";

  settings = {
    domain: {
      title: "站點網域 (鏡像切換)",
      type: "select",
      options: [
        { value: "https://www.wnacg.com", text: "主站 (www.wnacg.com)" },
        { value: "https://www.wnacg.ru", text: "鏡像 1 (www.wnacg.ru)" },
        { value: "https://www.wnacg.org", text: "鏡像 2 (www.wnacg.org)" },
        { value: "https://www.wnacg01.cc", text: "鏡像 3 (www.wnacg01.cc)" },
        { value: "https://www.wnacg02.cc", text: "鏡像 4 (www.wnacg02.cc)" },
        { value: "custom", text: "使用自訂網域" },
      ],
      default: "https://www.wnacg.com",
    },
    customDomain: {
      title: "自訂鏡像網域 (選填，如 https://www.wnacg.com)",
      type: "input",
      default: "",
    },
    testConnection: {
      title: "檢測目前網域連通性",
      type: "callback",
      callback: async () => {
        const origin = this.getBaseUrl();
        try {
          const res = await Network.get(origin + "/albums-index-page-1.html", this.buildHeaders(origin + "/"));
          if (res.status >= 200 && res.status < 300 && res.body && res.body.indexOf("gallary_item") >= 0) {
            UI.showMessage("連線正常：" + origin + " (HTTP " + res.status + ")");
          } else {
            UI.showMessage("連線異常：" + origin + " (HTTP " + res.status + ")，請嘗試切換鏡像或代理。");
          }
        } catch (err) {
          UI.showMessage("連線失敗：" + origin + " (" + String(err) + ")");
        }
      },
    },
  };

  init() {}

  getUserAgent() {
    return "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36";
  }

  normalizeOrigin(raw) {
    let s = String(raw || "").trim();
    if (!s) return "";
    if (s.indexOf("://") < 0) {
      s = "https://" + s.replace(/^\/+/, "");
    }
    s = s.replace(/\/+$/, "");
    return s;
  }

  getBaseUrl() {
    if (this._activeOrigin) {
      return this._activeOrigin;
    }
    const selected = String(this.loadSetting("domain") || "").trim();
    const custom = this.normalizeOrigin(this.loadSetting("customDomain"));
    if (selected === "custom" && custom) {
      return custom;
    }
    if (custom && !selected) {
      return custom;
    }
    if (selected && selected !== "custom") {
      return this.normalizeOrigin(selected) || this.baseUrl;
    }
    return this.baseUrl;
  }

  getCandidateOrigins() {
    const primary = this.getBaseUrl();
    const out = [primary];
    const selected = String(this.loadSetting("domain") || "").trim();
    if (selected === "custom") {
      return out;
    }
    for (let i = 0; i < this.mirrorOrigins.length; i++) {
      const m = this.mirrorOrigins[i];
      if (out.indexOf(m) < 0) out.push(m);
    }
    return out;
  }

  buildHeaders(referer) {
    const origin = this.getBaseUrl();
    return {
      "User-Agent": this.getUserAgent(),
      "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
      "Accept-Language": "zh-TW,zh;q=0.9,zh-CN;q=0.8,en;q=0.7",
      "Referer": referer || (origin + "/"),
    };
  }

  normalizeUrl(raw, originOverride) {
    let u = String(raw || "").trim();
    if (!u) return "";
    // Fix unescaped JSON slashes or HTML entities
    u = u.replace(/\\\//g, "/").replace(/&amp;/g, "&");
    // Some detail pages emit ////t4.qy0.ru/... (4 leading slashes)
    if (/^\/{2,}/.test(u)) {
      return "https:" + u.replace(/^\/+/, "//");
    }
    if (/^https?:\/\//i.test(u)) {
      return u;
    }
    const origin = originOverride || this.getBaseUrl();
    if (u.charAt(0) === "/") {
      return origin + u;
    }
    return origin + "/" + u;
  }

  cleanText(str) {
    return String(str || "")
      .replace(/&nbsp;/gi, " ")
      .replace(/\u00a0/g, " ")
      .replace(/\s+/g, " ")
      .trim();
  }

  extractAid(raw) {
    const s = String(raw || "").trim();
    if (!s) return "";
    if (/^\d+$/.test(s)) return s;
    const m = s.match(/(?:aid-|wnacg)(\d+)/i);
    return m ? m[1] : "";
  }

  extractAuthorFromTitle(title) {
    const t = String(title || "").trim();
    // Common doujin/manga title prefix: [Circle (Author)] Title or [Author] Title
    const m = t.match(/^[\[\(【]([^\]\)】]{1,48})[\]\)】]/);
    if (!m) return "";
    const candidate = this.cleanText(m[1]);
    if (!candidate) return "";
    if (/^(?:漢化|汉化|中文|中国翻訳|中國翻譯|無修正|无修正|DL版|CG|AI|合集|短篇)$/i.test(candidate)) {
      return "";
    }
    return candidate;
  }

  detectLanguage(title, cateText) {
    const combined = String(title || "") + " " + String(cateText || "");
    if (/漢化|汉化|中文|中國翻譯|中国翻訳|繁體|简体|繁中|簡中/i.test(combined)) return "中文";
    if (/日語|日语|沒有漢化|没有汉化|生肉/i.test(combined)) return "日語";
    if (/English|英文/i.test(combined)) return "English";
    return "";
  }

  categoryIdToLabel(cateClass) {
    const map = {
      "1": "同人誌·漢化",
      "2": "CG畫集",
      "3": "Cosplay",
      "5": "同人誌",
      "6": "單行本",
      "7": "雜誌&短篇",
      "9": "單行本·漢化",
      "10": "雜誌短篇·漢化",
      "12": "同人誌·日語",
      "13": "單行本·日語",
      "14": "雜誌短篇·日語",
      "16": "同人誌·English",
      "17": "單行本·English",
      "18": "雜誌短篇·English",
      "19": "韓漫",
      "20": "韓漫·漢化",
      "21": "韓漫·生肉",
      "22": "3D漫畫",
      "23": "3D漫畫·漢化",
      "24": "3D漫畫·其他",
      "37": "AI圖集",
    };
    const m = String(cateClass || "").match(/cate-(\d+)/);
    return m && map[m[1]] ? map[m[1]] : "";
  }

  async fetchHtml(url, referer) {
    const primaryOrigin = this.getBaseUrl();
    const candidates = url.indexOf(primaryOrigin) === 0 ? this.getCandidateOrigins() : [primaryOrigin];
    let lastError = null;
    for (let i = 0; i < candidates.length; i++) {
      const origin = candidates[i];
      const targetUrl = origin === primaryOrigin ? url : origin + url.slice(primaryOrigin.length);
      const targetRef = referer && referer.indexOf(primaryOrigin) === 0
        ? origin + referer.slice(primaryOrigin.length)
        : (origin + "/");
      try {
        const res = await Network.get(targetUrl, this.buildHeaders(targetRef));
        if (res.status >= 200 && res.status < 300) {
          if (origin !== primaryOrigin) {
            this._activeOrigin = origin;
          }
          return String(res.body || "");
        }
        if (res.status === 403 || res.status === 503) {
          lastError = new Error("HTTP " + res.status + "：站點可能觸發風控/盾，請在漫源設定中切換鏡像網域或使用「網頁登入」過盾。");
          continue;
        }
        lastError = new Error("請求失敗 HTTP " + res.status + " (" + targetUrl + ")");
      } catch (err) {
        lastError = err;
      }
    }
    throw lastError || new Error("請求失敗 (" + url + ")");
  }

  parseListItem(el, origin) {
    if (!el) return null;
    const link = el.querySelector(".title a") || el.querySelector(".pic_box a") || el.querySelector("a");
    if (!link) return null;
    const href = link.attributes["href"] || "";
    const id = this.extractAid(href);
    if (!id) return null;

    const img = el.querySelector(".pic_box img") || el.querySelector("img");
    let cover = "";
    if (img) {
      cover = this.normalizeUrl(
        img.attributes["data-original"] || img.attributes["src"] || "",
        origin
      );
    }

    const title = this.cleanText(
      link.attributes["title"] ||
        link.text ||
        (img ? img.attributes["alt"] : "") ||
        ("wnacg" + id)
    );

    const infoCol = el.querySelector(".info_col");
    const infoText = infoCol ? this.cleanText(infoCol.text) : "";
    const picBox = el.querySelector(".pic_box");
    const picClass = picBox ? (picBox.attributes["class"] || "") : "";
    const cateLabel = this.categoryIdToLabel(picClass);

    const tags = [];
    if (cateLabel) tags.push(cateLabel);
    const ctagEl = el.querySelector(".sr_ctag");
    if (ctagEl) {
      const ctag = this.cleanText(ctagEl.text);
      if (ctag && tags.indexOf(ctag) < 0) tags.push(ctag);
    }

    let maxPage = 0;
    const pageMatch = infoText.match(/(\d+)\s*張圖片/);
    if (pageMatch) {
      maxPage = parseInt(pageMatch[1], 10) || 0;
    }

    const subtitleParts = [];
    if (ctagEl) {
      const epMatch = infoText.match(/(\d+\s*話)/);
      subtitleParts.push(epMatch ? ("合集 · " + epMatch[1]) : "合集");
    } else if (maxPage > 0) {
      subtitleParts.push(maxPage + "P");
    }
    if (cateLabel) {
      subtitleParts.push(cateLabel);
    }
    const dateMatch = infoText.match(/20\d\d-\d\d-\d\d/);
    if (dateMatch) {
      subtitleParts.push(dateMatch[0]);
    }

    const subtitle = subtitleParts.length > 0 ? subtitleParts.join(" · ") : infoText;
    const language = this.detectLanguage(title, cateLabel);

    return new Comic({
      id,
      title,
      subTitle: subtitle,
      cover,
      tags,
      description: infoText,
      maxPage,
      language,
    });
  }

  parseMaxPage(doc, currentPage) {
    let maxP = currentPage > 0 ? currentPage : 1;
    const pagLinks = doc.querySelectorAll(".paginator a, .paginator span");
    for (let i = 0; i < pagLinks.length; i++) {
      const t = this.cleanText(pagLinks[i].text);
      if (/^\d+$/.test(t)) {
        const n = parseInt(t, 10);
        if (n > maxP) maxP = n;
      }
      const cls = pagLinks[i].attributes["class"] || "";
      if (cls.indexOf("next") >= 0 && pagLinks[i].querySelector("a")) {
        if (currentPage + 1 > maxP) maxP = currentPage + 1;
      }
    }
    // Search page displays total hits in <p class="result">大約有<b>2,983</b>項...
    const resultEl = doc.querySelector("p.result b");
    if (resultEl) {
      const totalStr = this.cleanText(resultEl.text).replace(/,/g, "");
      const total = parseInt(totalStr, 10);
      if (total > 0) {
        const est = Math.ceil(total / 24);
        if (est > maxP) maxP = est;
      }
    }
    return maxP;
  }

  async loadAlbumPage(url, page) {
    const origin = this.getBaseUrl();
    const html = await this.fetchHtml(url, origin + "/");
    const doc = new HtmlDocument(html);
    try {
      const nodes = doc.querySelectorAll("li.gallary_item");
      const comics = [];
      const seen = Object.create(null);
      for (let i = 0; i < nodes.length; i++) {
        const c = this.parseListItem(nodes[i], origin);
        if (c && c.id && !seen[c.id]) {
          seen[c.id] = true;
          comics.push(c);
        }
      }
      const maxPage = comics.length > 0 ? this.parseMaxPage(doc, page) : page;
      return { comics, maxPage };
    } finally {
      doc.dispose();
    }
  }

  account = {
    loginWithWebview: {
      url: "https://www.wnacg.com/users-login.html",
      checkStatus: (url, title) => {
        const u = String(url || "").toLowerCase();
        if (u.indexOf("users-login") >= 0) return false;
        const cookies = Network.getCookies(this.getBaseUrl() + "/");
        for (let i = 0; i < cookies.length; i++) {
          const n = String(cookies[i].name || "").toLowerCase();
          if (n.indexOf("mpic_") >= 0 || n.indexOf("auth") >= 0 || n.indexOf("session") >= 0 || n === "cf_clearance") {
            return true;
          }
        }
        return false;
      },
    },
    loginWithCookies: {
      fields: ["cookie"],
      validate: async (values) => {
        const origin = this.getBaseUrl();
        const raw = Array.isArray(values) && values.length > 0 ? String(values[0] || "") : "";
        if (!raw.trim()) return false;
        const pairs = raw.split(";");
        const list = [];
        for (let i = 0; i < pairs.length; i++) {
          const seg = pairs[i].trim();
          const eq = seg.indexOf("=");
          if (eq <= 0) continue;
          list.push(new Cookie({
            name: seg.slice(0, eq).trim(),
            value: seg.slice(eq + 1).trim(),
            domain: origin.replace(/^https?:\/\//i, "").split("/")[0],
            path: "/",
          }));
        }
        if (list.length > 0) {
          Network.setCookies(origin + "/", list);
        }
        const res = await Network.get(origin + "/users.html", this.buildHeaders(origin + "/"));
        return res.status >= 200 && res.status < 400;
      },
    },
    logout: () => {
      Network.deleteCookies(this.getBaseUrl() + "/");
    },
  };

  explore = [
    {
      title: "最新更新",
      type: "multiPageComicList",
      load: async (page) => {
        const p = page > 0 ? page : 1;
        return await this.loadAlbumPage(this.getBaseUrl() + "/albums-index-page-" + p + ".html", p);
      },
    },
    {
      title: "本週排行",
      type: "multiPageComicList",
      load: async (page) => {
        const p = page > 0 ? page : 1;
        return await this.loadAlbumPage(this.getBaseUrl() + "/albums-favorite_ranking-page-" + p + "-type-week.html", p);
      },
    },
    {
      title: "今日排行",
      type: "multiPageComicList",
      load: async (page) => {
        const p = page > 0 ? page : 1;
        return await this.loadAlbumPage(this.getBaseUrl() + "/albums-favorite_ranking-page-" + p + "-type-day.html", p);
      },
    },
    {
      title: "本月排行",
      type: "multiPageComicList",
      load: async (page) => {
        const p = page > 0 ? page : 1;
        return await this.loadAlbumPage(this.getBaseUrl() + "/albums-favorite_ranking-page-" + p + "-type-month.html", p);
      },
    },
    {
      title: "首頁精選",
      type: "singlePageWithMultiPart",
      load: async () => {
        const origin = this.getBaseUrl();
        const html = await this.fetchHtml(origin + "/", origin + "/");
        const doc = new HtmlDocument(html);
        try {
          const sections = {};
          const wraps = doc.querySelectorAll(".gallary_wrap");
          const fallbackTitles = ["同人誌 · CG畫集", "單行本", "雜誌 · 短篇", "Cosplay · 寫真", "推薦分區"];
          let secIdx = 0;

          const h2s = doc.querySelectorAll(".title_h2");
          const parsedTitles = [];
          for (let i = 0; i < h2s.length; i++) {
            const t = this.cleanText(h2s[i].text);
            if (t) parsedTitles.push(t);
          }

          for (let i = 0; i < wraps.length; i++) {
            const items = wraps[i].querySelectorAll("li.gallary_item");
            if (!items || items.length === 0) continue;
            const list = [];
            for (let j = 0; j < items.length; j++) {
              const c = this.parseListItem(items[j], origin);
              if (c) list.push(c);
            }
            if (list.length === 0) continue;
            let sectionName = parsedTitles[secIdx] || fallbackTitles[secIdx] || ("推薦分區 " + (secIdx + 1));
            if (sections[sectionName]) {
              sectionName = sectionName + " (" + (secIdx + 1) + ")";
            }
            sections[sectionName] = list;
            secIdx++;
          }

          if (Object.keys(sections).length === 0) {
            const allItems = doc.querySelectorAll("li.gallary_item");
            const list = [];
            for (let i = 0; i < allItems.length; i++) {
              const c = this.parseListItem(allItems[i], origin);
              if (c) list.push(c);
            }
            sections["最新精選"] = list;
          }
          return sections;
        } finally {
          doc.dispose();
        }
      },
    },
  ];

  category = {
    title: "紳士漫畫分類",
    parts: [
      {
        name: "綜合與排行",
        type: "fixed",
        categories: ["最新全部", "今日排行", "本週排行", "本月排行", "今年排行"],
        categoryParams: ["all", "rank:day", "rank:week", "rank:month", "rank:year"],
        itemType: "category",
      },
      {
        name: "同人誌",
        type: "fixed",
        categories: ["同人誌·全部", "同人誌·漢化", "同人誌·日語", "同人誌·English", "CG畫集", "AI圖集"],
        categoryParams: ["cate:5", "cate:1", "cate:12", "cate:16", "cate:2", "cate:37"],
        itemType: "category",
      },
      {
        name: "單行本",
        type: "fixed",
        categories: ["單行本·全部", "單行本·漢化", "單行本·日語", "單行本·English"],
        categoryParams: ["cate:6", "cate:9", "cate:13", "cate:17"],
        itemType: "category",
      },
      {
        name: "雜誌與短篇",
        type: "fixed",
        categories: ["雜誌短篇·全部", "雜誌短篇·漢化", "雜誌短篇·日語", "雜誌短篇·English"],
        categoryParams: ["cate:7", "cate:10", "cate:14", "cate:18"],
        itemType: "category",
      },
      {
        name: "3D與Cosplay",
        type: "fixed",
        categories: ["3D漫畫·全部", "3D漫畫·漢化", "3D漫畫·其他", "Cosplay寫真"],
        categoryParams: ["cate:22", "cate:23", "cate:24", "cate:3"],
        itemType: "category",
      },
    ],
  };

  categoryComics = {
    load: async (category, param, options, page) => {
      const p = page > 0 ? page : 1;
      const origin = this.getBaseUrl();
      const rawParam = String(param || "").trim();
      const rawCat = String(category || "").trim();
      const token = rawParam || rawCat;

      let url = origin + "/albums-index-page-" + p + ".html";
      if (!token || token === "all" || token === "最新全部") {
        url = origin + "/albums-index-page-" + p + ".html";
      } else if (token.indexOf("rank:") === 0) {
        const period = token.slice(5) || "week";
        url = origin + "/albums-favorite_ranking-page-" + p + "-type-" + encodeURIComponent(period) + ".html";
      } else if (token.indexOf("cate:") === 0) {
        const cid = token.slice(5);
        url = origin + "/albums-index-page-" + p + "-cate-" + encodeURIComponent(cid) + ".html";
      } else if (token.indexOf("tag:") === 0) {
        const tag = token.slice(4);
        url = origin + "/albums-index-page-" + p + "-tag-" + encodeURIComponent(tag) + ".html";
      } else if (token.indexOf("user:") === 0) {
        const uid = token.slice(5);
        url = origin + "/albums-user-page-" + p + "-uid-" + encodeURIComponent(uid) + ".html";
      } else if (/^\d+$/.test(token)) {
        url = origin + "/albums-index-page-" + p + "-cate-" + token + ".html";
      } else {
        // Fallback: treat unrecognized category token as a site tag
        url = origin + "/albums-index-page-" + p + "-tag-" + encodeURIComponent(token) + ".html";
      }

      return await this.loadAlbumPage(url, p);
    },
    optionList: [],
  };

  search = {
    load: async (keyword, options, page) => {
      const p = page > 0 ? page : 1;
      const kw = String(keyword || "").trim();
      const origin = this.getBaseUrl();
      if (!kw) {
        return await this.loadAlbumPage(origin + "/albums-index-page-" + p + ".html", p);
      }

      // Direct AID / wnacg URL jump on page 1
      if (p === 1) {
        const directMatch = kw.match(/^(?:https?:\/\/[^/\s]+\/photos-(?:index|slide|gallery)-aid-|wnacg)(\d+)(?:\.html)?$/i);
        const pureDigits = /^\d{4,8}$/.test(kw) ? kw : "";
        const directAid = directMatch ? directMatch[1] : pureDigits;
        if (directAid) {
          try {
            const det = await this.comic.loadInfo(directAid);
            if (det && det.title) {
              const directCard = new Comic({
                id: directAid,
                title: det.title,
                subTitle: det.subtitle || ("wnacg" + directAid),
                cover: det.cover,
                description: det.description,
                maxPage: det.maxPage || 0,
                language: det.language || "",
              });
              if (directMatch) {
                return { comics: [directCard], maxPage: 1 };
              }
              // For bare numeric query, prepend exact match to normal search results
              const sort = (Array.isArray(options) && options[0]) ? String(options[0]) : "create_time_DESC";
              const searchUrl = origin + "/search/?q=" + encodeURIComponent(kw) + "&f=_all&s=" + encodeURIComponent(sort) + "&syn=yes&p=1";
              const res = await this.loadAlbumPage(searchUrl, 1);
              const merged = [directCard];
              for (let i = 0; i < res.comics.length; i++) {
                if (res.comics[i].id !== directAid) merged.push(res.comics[i]);
              }
              return { comics: merged, maxPage: res.maxPage };
            }
          } catch (_) {
            // Fall through to normal search if direct AID doesn't exist
          }
        }
      }

      const sort = (Array.isArray(options) && options[0]) ? String(options[0]) : "create_time_DESC";
      const url = origin + "/search/?q=" + encodeURIComponent(kw) + "&f=_all&s=" + encodeURIComponent(sort) + "&syn=yes&p=" + p;
      return await this.loadAlbumPage(url, p);
    },
    optionList: [
      {
        label: "排序",
        options: [
          "create_time_DESC-最新",
          "heat_day_DESC-今日熱度",
          "heat_week_DESC-本週熱度",
          "heat_month_DESC-本月熱度",
          "heat_year_DESC-今年熱度",
        ],
        default: "create_time_DESC",
      },
    ],
  };

  parseSeriesChaptersFromDoc(doc) {
    const out = [];
    const seen = Object.create(null);
    const links = doc.querySelectorAll(".sr_compact a[data-chid], .sr_grid a[data-chid], a[data-chid]");
    for (let i = 0; i < links.length; i++) {
      const a = links[i];
      const chid = this.extractAid(a.attributes["data-chid"] || a.attributes["href"] || "");
      if (!chid || seen[chid]) continue;
      seen[chid] = true;
      const rawTitle = this.cleanText(a.text || a.attributes["title"] || ("第" + (out.length + 1) + "話"));
      out.push({ id: chid, title: rawTitle });
    }
    return out;
  }

  parseGalleryImages(body, origin) {
    const text = String(body || "");
    let host = "";
    const hostMatch = text.match(/var\s+fast_img_host\s*=\s*\\?"([^"\\]*)\\?"/);
    if (hostMatch && hostMatch[1]) {
      host = hostMatch[1].replace(/\\\//g, "/");
    }

    const urls = [];
    const seen = Object.create(null);

    const pushCandidate = (raw) => {
      let u = String(raw || "").trim();
      if (!u) return;
      u = u.replace(/\\\//g, "/").replace(/&amp;/g, "&");
      // Filter out site promo/placeholder banners (e.g. /themes/weitu/images/bg/shoucang.jpg)
      const lower = u.toLowerCase();
      if (
        lower.indexOf("/themes/") >= 0 ||
        lower.indexOf("shoucang") >= 0 ||
        lower.indexOf("shishen") >= 0 ||
        lower.indexOf("loading.jpg") >= 0 ||
        lower.indexOf("noimage") >= 0
      ) {
        return;
      }
      if (host && u.indexOf("://") < 0 && u.indexOf("//") !== 0) {
        u = host + u;
      }
      // Real comic images on wnacg are CDN URLs starting with // or http(s)://
      if (!/^(\/\/|https?:\/\/)/i.test(u)) {
        return;
      }
      const norm = this.normalizeUrl(u, origin);
      if (!norm || seen[norm]) return;
      seen[norm] = true;
      urls.push(norm);
    };

    // Pattern 1: imglist entries `{ url: fast_img_host+"//img5.qy0.ru/data/...jpg?verify=...", caption: ... }`
    const reImgList = /url\s*:\s*(?:fast_img_host\s*\+\s*)?\\?["']([^"'\\]+)\\?["']/gi;
    let m;
    while ((m = reImgList.exec(text)) !== null) {
      pushCandidate(m[1]);
    }

    // Pattern 2: fallback direct image URLs inside gallery/slide script
    if (urls.length === 0) {
      const reDirect = /((?:https?:)?\/\/[^\s"'<>\\]+\.(?:jpg|jpeg|png|webp|gif)(?:\?[^\s"'<>\\]*)?)/gi;
      while ((m = reDirect.exec(text)) !== null) {
        pushCandidate(m[1]);
      }
    }

    return urls;
  }

  comic = {
    loadInfo: async (id) => {
      const aid = this.extractAid(id) || String(id || "").trim();
      const origin = this.getBaseUrl();
      const detailUrl = origin + "/photos-index-aid-" + encodeURIComponent(aid) + ".html";
      const html = await this.fetchHtml(detailUrl, origin + "/");
      const doc = new HtmlDocument(html);
      try {
        const h2 = doc.querySelector("#bodywrap h2") || doc.querySelector("h2");
        const title = this.cleanText(h2 ? h2.text : "") || ("wnacg" + aid);

        const coverEl = doc.querySelector(".uwthumb img") || doc.querySelector(".asTB .asTBcell img");
        const cover = coverEl
          ? this.normalizeUrl(coverEl.attributes["src"] || coverEl.attributes["data-original"] || "", origin)
          : "";

        let categoryText = "";
        let pageCount = 0;
        let favCount = 0;
        const labels = doc.querySelectorAll(".uwconn label");
        for (let i = 0; i < labels.length; i++) {
          const lt = this.cleanText(labels[i].text);
          if (lt.indexOf("分類：") === 0 || lt.indexOf("分类：") === 0) {
            categoryText = lt.slice(3).trim();
          } else if (lt.indexOf("頁數：") === 0 || lt.indexOf("页数：") === 0) {
            const pm = lt.match(/(\d+)/);
            if (pm) pageCount = parseInt(pm[1], 10) || 0;
          } else if (lt.indexOf("收藏：") === 0) {
            const fm = lt.match(/(\d+)/);
            if (fm) favCount = parseInt(fm[1], 10) || 0;
          }
        }

        let description = "";
        const ps = doc.querySelectorAll(".uwconn p");
        for (let i = 0; i < ps.length; i++) {
          const pt = this.cleanText(ps[i].text);
          if (pt.indexOf("簡介：") === 0 || pt.indexOf("简介：") === 0) {
            description = pt.slice(3).trim();
            break;
          }
        }

        const uploaderEl = doc.querySelector(".uwuinfo a p") || doc.querySelector(".uwuinfo p");
        const uploader = uploaderEl ? this.cleanText(uploaderEl.text) : "";

        // Parse upload/update date from first thumbnail or info block
        let updateTime = "";
        const firstInfoCol = doc.querySelector(".gallary_wrap .info_col");
        if (firstInfoCol) {
          const dm = this.cleanText(firstInfoCol.text).match(/20\d\d-\d\d-\d\d/);
          if (dm) updateTime = dm[0];
        }

        // Parse tags
        const tagList = [];
        const tagSeen = Object.create(null);
        const tagEls = doc.querySelectorAll(".addtags a.tagshow");
        for (let i = 0; i < tagEls.length; i++) {
          const t = this.cleanText(tagEls[i].text || tagEls[i].attributes["data-tag"] || "");
          if (t && !tagSeen[t]) {
            tagSeen[t] = true;
            tagList.push(t);
          }
        }

        const tags = {};
        if (categoryText) {
          tags["分類"] = [categoryText];
        }
        const author = this.extractAuthorFromTitle(title);
        if (author) {
          tags["作者"] = [author];
        }
        if (uploader) {
          tags["投稿者"] = [uploader];
        }
        if (tagList.length > 0) {
          tags["標籤"] = tagList;
        }

        // Parse chapters: check whether this album is a multi-chapter Series (合集)
        const chapters = new Map();
        const srPub = doc.getElementById("sr_pub");
        const seriesChapters = this.parseSeriesChaptersFromDoc(doc);
        if (seriesChapters.length > 0) {
          for (let i = 0; i < seriesChapters.length; i++) {
            chapters.set(seriesChapters[i].id, seriesChapters[i].title);
          }
          // Fetch remaining pages if series has more than 1 page of chapters
          if (srPub) {
            const totalEp = parseInt(srPub.attributes["data-total"] || "0", 10) || 0;
            const perPage = parseInt(srPub.attributes["data-per"] || "12", 10) || 12;
            const totalPages = Math.min(20, Math.ceil(totalEp / Math.max(1, perPage)));
            for (let pg = 2; pg <= totalPages; pg++) {
              try {
                const pgUrl = origin + "/photos-index-aid-" + encodeURIComponent(aid) + "-page-" + pg + ".html";
                const pgHtml = await this.fetchHtml(pgUrl, detailUrl);
                const pgDoc = new HtmlDocument(pgHtml);
                try {
                  const more = this.parseSeriesChaptersFromDoc(pgDoc);
                  for (let k = 0; k < more.length; k++) {
                    if (!chapters.has(more[k].id)) {
                      chapters.set(more[k].id, more[k].title);
                    }
                  }
                } finally {
                  pgDoc.dispose();
                }
              } catch (_) {
                break;
              }
            }
          }
        } else {
          // Standard single-album comic: expose one explicit chapter so MyDouyin ComicReader opens directly
          const chTitle = pageCount > 0 ? ("全一話 (" + pageCount + "P)") : "全一話";
          chapters.set(aid, chTitle);
        }

        // Parse similar recommendations (.ar_wrap .ar_item)
        const recommend = [];
        const recSeen = Object.create(null);
        const recEls = doc.querySelectorAll(".ar_wrap a.ar_item");
        for (let i = 0; i < recEls.length; i++) {
          const recId = this.extractAid(recEls[i].attributes["href"] || "");
          if (!recId || recId === aid || recSeen[recId]) continue;
          recSeen[recId] = true;
          const rImg = recEls[i].querySelector("img");
          const rTitleEl = recEls[i].querySelector(".ar_title");
          const rTitle = this.cleanText(
            (rTitleEl ? rTitleEl.text : "") ||
              recEls[i].attributes["title"] ||
              ("wnacg" + recId)
          );
          const rCover = rImg
            ? this.normalizeUrl(rImg.attributes["data-original"] || rImg.attributes["src"] || "", origin)
            : "";
          recommend.push(new Comic({
            id: recId,
            title: rTitle,
            cover: rCover,
          }));
        }

        const subParts = [];
        if (categoryText) subParts.push(categoryText);
        if (seriesChapters.length > 0) {
          subParts.push("合集 · 共" + chapters.size + "話");
        } else if (pageCount > 0) {
          subParts.push(pageCount + "P");
        }
        if (favCount > 0) subParts.push("收藏 " + favCount);
        const subtitle = subParts.join(" · ");

        const descLines = [];
        if (description) descLines.push(description);
        descLines.push("編號：wnacg" + aid + (pageCount > 0 ? (" · 共 " + pageCount + " 頁") : "") + (favCount > 0 ? (" · 收藏 " + favCount) : ""));

        return new ComicDetails({
          id: aid,
          title,
          subtitle,
          cover,
          description: descLines.join("\n"),
          tags,
          chapters,
          recommend,
          uploader,
          updateTime,
          uploadTime: updateTime,
          url: detailUrl,
          maxPage: pageCount,
          likesCount: favCount,
          language: this.detectLanguage(title, categoryText),
        });
      } finally {
        doc.dispose();
      }
    },

    loadEp: async (comicId, epId) => {
      const origin = this.getBaseUrl();
      const targetAid = this.extractAid(epId) || this.extractAid(comicId) || String(epId || comicId || "").trim();
      if (!targetAid) {
        throw new Error("無效的漫畫編號");
      }

      const referer = origin + "/photos-slide-aid-" + encodeURIComponent(targetAid) + ".html";

      // Primary: fast JS gallery endpoint containing all signed image URLs
      const galleryUrl = origin + "/photos-gallery-aid-" + encodeURIComponent(targetAid) + ".html";
      const galBody = await this.fetchHtml(galleryUrl, referer);
      let images = this.parseGalleryImages(galBody, origin);

      // Fallback 1: slide reader page
      if (images.length === 0) {
        try {
          const slideBody = await this.fetchHtml(referer, origin + "/photos-index-aid-" + encodeURIComponent(targetAid) + ".html");
          images = this.parseGalleryImages(slideBody, origin);
        } catch (_) {}
      }

      // Fallback 2: if caller passed a Series aid directly, resolve its first child chapter
      if (images.length === 0 && targetAid === this.extractAid(comicId)) {
        try {
          const detHtml = await this.fetchHtml(origin + "/photos-index-aid-" + encodeURIComponent(targetAid) + ".html", origin + "/");
          const detDoc = new HtmlDocument(detHtml);
          let firstChild = "";
          try {
            const chs = this.parseSeriesChaptersFromDoc(detDoc);
            if (chs.length > 0) firstChild = chs[0].id;
          } finally {
            detDoc.dispose();
          }
          if (firstChild && firstChild !== targetAid) {
            const childBody = await this.fetchHtml(
              origin + "/photos-gallery-aid-" + encodeURIComponent(firstChild) + ".html",
              origin + "/photos-slide-aid-" + encodeURIComponent(firstChild) + ".html"
            );
            images = this.parseGalleryImages(childBody, origin);
          }
        } catch (_) {}
      }

      if (images.length === 0) {
        throw new Error("未解析到漫畫圖片（aid=" + targetAid + "），請檢查網路或切換鏡像網域。");
      }
      return { images };
    },

    onImageLoad: (url, comicId, epId) => {
      const origin = this.getBaseUrl();
      return {
        url: this.normalizeUrl(url, origin),
        headers: {
          "User-Agent": this.getUserAgent(),
          "Referer": origin + "/",
          "Accept": "image/avif,image/webp,image/apng,image/*,*/*;q=0.8",
        },
      };
    },

    onThumbnailLoad: (url) => {
      const origin = this.getBaseUrl();
      return {
        url: this.normalizeUrl(url, origin),
        headers: {
          "User-Agent": this.getUserAgent(),
          "Referer": origin + "/",
          "Accept": "image/avif,image/webp,image/apng,image/*,*/*;q=0.8",
        },
      };
    },

    onClickTag: (namespace, tag) => {
      const ns = String(namespace || "").trim();
      const val = String(tag || "").trim();
      if (!val) return null;
      if (ns === "作者" || ns === "投稿者") {
        return { action: "search", keyword: val };
      }
      if (ns === "分類") {
        const cateMap = {
          "同人誌／漢化": "cate:1",
          "同人誌／日語": "cate:12",
          "同人誌／English": "cate:16",
          "同人誌／CG畫集": "cate:2",
          "同人誌／AI圖集": "cate:37",
          "同人誌／3D漫畫": "cate:22",
          "同人誌／Cosplay": "cate:3",
          "單行本／漢化": "cate:9",
          "單行本／日語": "cate:13",
          "單行本／English": "cate:17",
          "雜誌&短篇／漢化": "cate:10",
          "雜誌&短篇／日語": "cate:14",
          "雜誌&短篇／English": "cate:18",
          "3D&漫畫／漢化": "cate:23",
          "3D&漫畫／其他": "cate:24",
        };
        if (cateMap[val]) {
          return { action: "category", keyword: val, param: cateMap[val] };
        }
        return { action: "search", keyword: val };
      }
      return { action: "category", keyword: "tag:" + val, param: "tag:" + val };
    },
  };
}
