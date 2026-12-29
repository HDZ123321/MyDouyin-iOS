/**
 * 美漫中文 (Baozi US Comics) - Venera / MyDouyin ComicSource Plugin
 * Site: https://www.twmanga.com/ (region=en 欧美/美漫中文专区，免费免登录)
 * Features:
 *   - Explore tabs: 美漫最新, 美漫科幻超英, 美漫冒险动作, 美漫悬疑暗黑, 美漫完结全集
 *   - Full US-comic category browsing + 连载状态 & 首字母 A-Z 筛选 + DC/漫威/Image 热门系列直达
 *   - Chinese & English search (蝙蝠侠, 蜘蛛侠, 无敌少侠, 复仇者, 超人, X战警, 死侍, 黑袍纠察队...)
 *   - Full chapter list extraction (#chapter-items + #chapters_other_list) in reading order
 *   - Automatic multi-subpage chapter image loading (_2.html, _3.html...) with dedupe & CDN headers
 *   - Simplified/Traditional Chinese switch (cn/tw) and mirror domain fallback settings
 */

class MeimanBaoziSource extends ComicSource {
  name = "美漫中文";
  key = "meiman_baozi";
  version = "1.0.0";
  minAppVersion = "1.0.0";
  url = "https://raw.githubusercontent.com/HDZ123321/MyDouyin/main/plugins/comic/meiman.js";
  description = "免费中文美漫源（DC / 漫威 / Image 等全汉化）：支持美漫最新、科幻超英、动作冒险、悬疑暗黑、完结全集、题材筛选与中英文搜索。";

  baseUrl = "https://www.twmanga.com";
  coverHost = "https://static-tw.baozimh.com";
  chapterHost = "https://www.twbzmg.com";
  mirrorOrigins = [
    "https://www.twmanga.com",
    "https://cn.czmanga.com",
    "https://www.czmanga.com",
    "https://www.baozimh.com",
  ];
  _activeOrigin = "";

  settings = {
    domain: {
      title: "站点镜像域名",
      type: "select",
      options: [
        { value: "https://www.twmanga.com", text: "推荐镜像 1 (www.twmanga.com)" },
        { value: "https://cn.czmanga.com", text: "镜像 2 (cn.czmanga.com)" },
        { value: "https://www.czmanga.com", text: "镜像 3 (www.czmanga.com)" },
        { value: "https://www.baozimh.com", text: "主站 (www.baozimh.com)" },
        { value: "custom", text: "使用自定义域名" },
      ],
      default: "https://www.twmanga.com",
    },
    language: {
      title: "中文简繁显示",
      type: "select",
      options: [
        { value: "cn", text: "简体中文 (cn)" },
        { value: "tw", text: "繁體中文 (tw)" },
      ],
      default: "cn",
    },
    customDomain: {
      title: "自定义镜像域名 (选填，如 https://www.twmanga.com)",
      type: "input",
      default: "",
    },
    testConnection: {
      title: "检测美漫源连通性",
      type: "callback",
      callback: async () => {
        const origin = this.getBaseUrl();
        try {
          const url = this.buildListApiUrl("all", "all", "*", 1, 6);
          const res = await Network.get(url, this.buildHeaders(origin + "/classify"));
          if (res.status >= 200 && res.status < 300 && res.body && res.body.indexOf('"items"') >= 0) {
            UI.showMessage("连接正常：" + origin + " (HTTP " + res.status + ")");
          } else {
            UI.showMessage("连接异常：" + origin + " (HTTP " + res.status + ")，请在漫源设置切换镜像。");
          }
        } catch (err) {
          UI.showMessage("连接失败：" + origin + " (" + String(err) + ")");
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
    return s.replace(/\/+$/, "");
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
    if (selected === "custom") return out;
    for (let i = 0; i < this.mirrorOrigins.length; i++) {
      const m = this.mirrorOrigins[i];
      if (out.indexOf(m) < 0) out.push(m);
    }
    return out;
  }

  getLanguage() {
    const lang = String(this.loadSetting("language") || "cn").trim().toLowerCase();
    return lang === "tw" ? "tw" : "cn";
  }

  buildHeaders(referer) {
    const origin = this.getBaseUrl();
    return {
      "User-Agent": this.getUserAgent(),
      "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,application/json,*/*;q=0.8",
      "Accept-Language": "zh-CN,zh;q=0.9,zh-TW;q=0.8,en;q=0.7",
      "Referer": referer || (origin + "/"),
    };
  }

  normalizeUrl(raw, originOverride) {
    let u = String(raw || "").trim();
    if (!u) return "";
    u = u.replace(/\\\//g, "/").replace(/&amp;/g, "&");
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

  buildCoverUrl(topicImg) {
    const raw = String(topicImg || "").trim();
    if (!raw) return "";
    if (/^https?:\/\//i.test(raw) || raw.indexOf("//") === 0) {
      return this.normalizeUrl(raw);
    }
    const clean = raw.replace(/^\/+/, "");
    return this.coverHost + "/cover/" + clean + "?w=285&h=375&q=100";
  }

  cleanText(s) {
    return String(s || "")
      .replace(/<[^>]+>/g, " ")
      .replace(/&nbsp;/gi, " ")
      .replace(/&amp;/gi, "&")
      .replace(/&lt;/gi, "<")
      .replace(/&gt;/gi, ">")
      .replace(/&quot;/gi, '"')
      .replace(/&#39;/gi, "'")
      .replace(/\s+/g, " ")
      .trim();
  }

  extractComicId(rawHref) {
    const s = String(rawHref || "").trim();
    if (!s) return "";
    const m = s.match(/\/comic\/([^/?#]+)/i);
    if (m && m[1]) {
      return decodeURIComponent(m[1]).trim();
    }
    if (/^[a-z0-9][a-z0-9_-]*$/i.test(s)) {
      return s;
    }
    return "";
  }

  buildListApiUrl(typeSlug, stateSlug, filterSlug, page, limit) {
    const origin = this.getBaseUrl();
    const t = encodeURIComponent(typeSlug || "all");
    const st = encodeURIComponent(stateSlug || "all");
    const fl = encodeURIComponent(filterSlug || "*");
    const p = Math.max(1, parseInt(page, 10) || 1);
    const lim = Math.max(1, parseInt(limit, 10) || 36);
    const lang = this.getLanguage();
    return (
      origin +
      "/api/bzmhq/amp_comic_list?type=" + t +
      "&region=en&state=" + st +
      "&filter=" + fl +
      "&page=" + p +
      "&limit=" + lim +
      "&language=" + lang +
      "&__amp_source_origin=" + encodeURIComponent(origin)
    );
  }

  parseApiItems(body) {
    let parsed = null;
    try {
      parsed = JSON.parse(String(body || "{}"));
    } catch (_) {
      return { comics: [], hasMore: false };
    }
    const rawItems = Array.isArray(parsed.items) ? parsed.items : [];
    const seen = {};
    const comics = [];
    for (let i = 0; i < rawItems.length; i++) {
      const it = rawItems[i] || {};
      const id = String(it.comic_id || "").trim();
      if (!id || seen[id]) continue;
      seen[id] = true;
      const title = this.cleanText(it.name || id);
      const author = this.cleanText(it.author || "");
      const tags = Array.isArray(it.type_names)
        ? it.type_names.map((x) => this.cleanText(x)).filter(Boolean)
        : [];
      const cover = this.buildCoverUrl(it.topic_img || "");
      comics.push(
        new Comic({
          id: id,
          title: title,
          subTitle: author || "欧美漫画",
          cover: cover,
          tags: tags,
          description: author ? "厂牌/作者：" + author : "",
        })
      );
    }
    const hasMore = Boolean(parsed.next && String(parsed.next).trim().length > 0 && comics.length > 0);
    return { comics: comics, hasMore: hasMore };
  }

  async loadUSComicList(typeSlug, stateSlug, filterSlug, page) {
    const p = Math.max(1, parseInt(page, 10) || 1);
    const primaryOrigin = this.getBaseUrl();
    const candidates = this.getCandidateOrigins();
    let lastErr = null;
    for (let i = 0; i < candidates.length; i++) {
      const origin = candidates[i];
      const baseUrl = this.buildListApiUrl(typeSlug, stateSlug, filterSlug, p, 36);
      const url = origin === primaryOrigin
        ? baseUrl
        : origin + baseUrl.slice(primaryOrigin.length).replace(encodeURIComponent(primaryOrigin), encodeURIComponent(origin));
      try {
        const res = await Network.get(url, this.buildHeaders(origin + "/classify"));
        if (res.status >= 200 && res.status < 300) {
          if (origin !== primaryOrigin) {
            this._activeOrigin = origin;
          }
          const parsed = this.parseApiItems(res.body);
          return {
            comics: parsed.comics,
            maxPage: parsed.hasMore ? p + 1 : p,
          };
        }
        lastErr = "加载美漫列表失败：HTTP " + res.status;
      } catch (err) {
        lastErr = err;
      }
    }
    throw lastErr || "加载美漫列表失败";
  }

  parseSearchCards(html) {
    const doc = new HtmlDocument(html);
    const nodes = doc.querySelectorAll("div.comics-card");
    const comics = [];
    const seen = {};
    for (let i = 0; i < nodes.length; i++) {
      const card = nodes[i];
      const posterLink = card.querySelector("a.comics-card__poster") || card.querySelector("a[href*='/comic/']");
      if (!posterLink) continue;
      const id = this.extractComicId(posterLink.attributes["href"]);
      if (!id || seen[id]) continue;
      seen[id] = true;

      const titleEl = card.querySelector(".comics-card__title h3") || card.querySelector("h3");
      const title = this.cleanText(
        (titleEl && titleEl.text) ||
        posterLink.attributes["title"] ||
        posterLink.attributes["aria-label"] ||
        id
      );

      let cover = "";
      const ampImgs = card.querySelectorAll("amp-img");
      for (let j = 0; j < ampImgs.length; j++) {
        const src = String(ampImgs[j].attributes["src"] || "").trim();
        if (src && src.indexOf("default_cover") < 0) {
          cover = this.normalizeUrl(src);
          break;
        }
      }
      if (!cover) {
        const imgEl = card.querySelector("img");
        if (imgEl) {
          const src = String(imgEl.attributes["data-src"] || imgEl.attributes["src"] || "").trim();
          if (src && src.indexOf("default_cover") < 0) {
            cover = this.normalizeUrl(src);
          }
        }
      }
      if (!cover) {
        cover = this.buildCoverUrl(id + ".jpg");
      }

      const subEl = card.querySelector("small.tags") || card.querySelector(".comics-card__info small");
      const subTitle = this.cleanText(subEl ? subEl.text : "");
      const tabEls = card.querySelectorAll(".tabs .tab");
      const tags = [];
      for (let t = 0; t < tabEls.length; t++) {
        const label = this.cleanText(tabEls[t].text);
        if (label) tags.push(label);
      }

      comics.push(
        new Comic({
          id: id,
          title: title,
          subTitle: subTitle,
          cover: cover,
          tags: tags,
        })
      );
    }
    doc.dispose();
    return comics;
  }

  explore = [
    {
      title: "美漫最新",
      type: "singlePageWithMultiPart",
      load: async () => {
        const latest = await this.loadUSComicList("all", "all", "*", 1);
        const sciFi = await this.loadUSComicList("kehuan", "all", "*", 1);
        const finished = await this.loadUSComicList("all", "pub", "*", 1);
        const result = {};
        if (latest.comics.length > 0) result["美漫最新更新"] = latest.comics.slice(0, 18);
        if (sciFi.comics.length > 0) result["科幻与超级英雄"] = sciFi.comics.slice(0, 12);
        if (finished.comics.length > 0) result["完结美漫全集"] = finished.comics.slice(0, 12);
        return result;
      },
    },
    {
      title: "科幻超英",
      type: "multiPageComicList",
      load: async (page) => {
        return await this.loadUSComicList("kehuan", "all", "*", page);
      },
    },
    {
      title: "动作冒险",
      type: "multiPageComicList",
      load: async (page) => {
        return await this.loadUSComicList("mouxian", "all", "*", page);
      },
    },
    {
      title: "悬疑暗黑",
      type: "multiPageComicList",
      load: async (page) => {
        return await this.loadUSComicList("xuanyi", "all", "*", page);
      },
    },
    {
      title: "完结全集",
      type: "multiPageComicList",
      load: async (page) => {
        return await this.loadUSComicList("all", "pub", "*", page);
      },
    },
  ];

  category = {
    title: "美漫分类",
    parts: [
      {
        name: "美漫题材",
        type: "fixed",
        categories: [
          "全部美漫",
          "科幻超英",
          "冒险动作",
          "悬疑暗黑",
          "格斗",
          "战争",
          "剧情",
          "奇幻",
          "热血",
          "都市",
          "推理",
          "搞笑",
          "其它",
        ],
        itemType: "category",
        categoryParams: [
          "all",
          "kehuan",
          "mouxian",
          "xuanyi",
          "gedou",
          "zhanzheng",
          "juqing",
          "qihuan",
          "rexie",
          "dushi",
          "tuili",
          "gaoxiao",
          "qita",
        ],
      },
      {
        name: "热门系列 / 厂牌直达",
        type: "fixed",
        categories: [
          "蝙蝠侠",
          "蜘蛛侠",
          "无敌少侠",
          "复仇者",
          "超人",
          "X战警",
          "正义联盟",
          "死侍",
          "闪电侠",
          "黑袍纠察队",
          "行尸走肉",
          "毒液",
          "钢铁侠",
          "美国队长",
          "绿灯侠",
        ],
        itemType: "search",
      },
    ],
    enableRankingPage: false,
  };

  categoryComics = {
    load: async (category, param, options, page) => {
      const typeSlug = String(param || "").trim() || this.mapCategoryNameToSlug(category);
      const stateSlug = (options && options[0]) ? String(options[0]) : "all";
      const filterSlug = (options && options[1]) ? String(options[1]) : "*";
      return await this.loadUSComicList(typeSlug, stateSlug, filterSlug, page);
    },
    optionList: [
      {
        options: [
          "all-全部状态",
          "serial-连载中",
          "pub-已完结",
        ],
      },
      {
        options: [
          "*-全部首字母",
          "A-A", "B-B", "C-C", "D-D", "E-E", "F-F", "G-G",
          "H-H", "I-I", "J-J", "K-K", "L-L", "M-M", "N-N",
          "O-O", "P-P", "Q-Q", "R-R", "S-S", "T-T", "U-U",
          "V-V", "W-W", "X-X", "Y-Y", "Z-Z", "0-0-9",
        ],
      },
    ],
  };

  mapCategoryNameToSlug(name) {
    const table = {
      "全部美漫": "all",
      "科幻超英": "kehuan",
      "科幻": "kehuan",
      "冒险动作": "mouxian",
      "冒险": "mouxian",
      "冒險": "mouxian",
      "悬疑暗黑": "xuanyi",
      "悬疑": "xuanyi",
      "懸疑": "xuanyi",
      "格斗": "gedou",
      "格鬥": "gedou",
      "战争": "zhanzheng",
      "戰爭": "zhanzheng",
      "剧情": "juqing",
      "劇情": "juqing",
      "奇幻": "qihuan",
      "热血": "rexie",
      "熱血": "rexie",
      "都市": "dushi",
      "推理": "tuili",
      "搞笑": "gaoxiao",
      "其它": "qita",
      "其他": "qita",
    };
    return table[String(name || "").trim()] || "all";
  }

  search = {
    load: async (keyword, options, page) => {
      const kw = String(keyword || "").trim();
      if (!kw) return { comics: [], maxPage: 1 };

      // Direct detail URL support
      if (/\/comic\/[^/?#]+/i.test(kw)) {
        const directId = this.extractComicId(kw);
        if (directId) {
          const details = await this.comic.loadInfo(directId);
          return {
            comics: [
              new Comic({
                id: directId,
                title: details.title,
                cover: details.cover,
                subTitle: details.subTitle || "",
                description: details.description || "",
              }),
            ],
            maxPage: 1,
          };
        }
      }

      const origin = this.getBaseUrl();
      const url = origin + "/search?q=" + encodeURIComponent(kw);
      const res = await Network.get(url, this.buildHeaders(origin + "/"));
      if (res.status !== 200) {
        throw "搜索失败：HTTP " + res.status;
      }
      const comics = this.parseSearchCards(res.body);
      return {
        comics: comics,
        maxPage: 1,
      };
    },
    optionList: [],
  };

  parseChaptersFromDetail(doc, comicId) {
    const chapters = new Map();
    const seenSlots = {};

    const collectLinks = (links) => {
      for (let i = 0; i < links.length; i++) {
        const a = links[i];
        const href = String(a.attributes["href"] || "").replace(/&amp;/g, "&");
        if (!href) continue;

        let sec = "0";
        let slot = "";
        const m1 = href.match(/section_slot=(\d+)[^0-9]*chapter_slot=(\d+)/i);
        const m2 = href.match(/\/comic\/chapter\/[^/]+\/(\d+)_(\d+)\.html/i);
        if (m1) {
          sec = m1[1];
          slot = m1[2];
        } else if (m2) {
          sec = m2[1];
          slot = m2[2];
        } else {
          continue;
        }
        const epId = sec + "_" + slot;
        if (seenSlots[epId]) continue;
        seenSlots[epId] = true;

        const spanEl = a.querySelector("span");
        const label = this.cleanText((spanEl && spanEl.text) || a.text) || ("第" + (Number(slot) + 1) + "话");
        chapters.set(epId, label);
      }
    };

    const primaryLinks = doc.querySelectorAll("#chapter-items a.comics-chapters__item");
    const otherLinks = doc.querySelectorAll("#chapters_other_list a.comics-chapters__item");
    if (primaryLinks.length > 0 || otherLinks.length > 0) {
      collectLinks(primaryLinks);
      collectLinks(otherLinks);
    } else {
      collectLinks(doc.querySelectorAll("a.comics-chapters__item"));
    }

    // Fallback: extract any chapter_slot links if custom mirror template omits classes
    if (chapters.size === 0) {
      collectLinks(doc.querySelectorAll("a[href*='chapter_slot=']"));
    }
    return chapters;
  }

  parseChapterImages(html) {
    const images = [];
    const seen = {};

    const addUrl = (raw) => {
      const u = this.normalizeUrl(raw);
      if (!u) return;
      if (u.indexOf("default_cover") >= 0 || u.indexOf("logo") >= 0 || u.indexOf("favicon") >= 0) return;
      if (!/\.(?:jpg|jpeg|png|webp|avif)(?:\?|$)/i.test(u)) return;
      if (seen[u]) return;
      seen[u] = true;
      images.push(u);
    };

    const doc = new HtmlDocument(html);
    const ampImgs = doc.querySelectorAll(".comic-contain amp-img.comic-contain__item, amp-img.comic-contain__item");
    for (let i = 0; i < ampImgs.length; i++) {
      const el = ampImgs[i];
      addUrl(el.attributes["data-src"] || el.attributes["src"]);
    }
    if (images.length === 0) {
      const imgs = doc.querySelectorAll(".comic-contain img, .comic-contain amp-img");
      for (let i = 0; i < imgs.length; i++) {
        const el = imgs[i];
        addUrl(el.attributes["data-src"] || el.attributes["src"]);
      }
    }

    // Detect in-chapter pagination ("下一頁" / "下一页" pointing to sec_slot_2.html, sec_slot_3.html...)
    let nextSubPageUrl = "";
    const nextAnchor = doc.querySelector("a#next-chapter") || doc.querySelector(".next_chapter a");
    if (nextAnchor) {
      const href = String(nextAnchor.attributes["href"] || "").trim();
      const txt = this.cleanText(nextAnchor.text);
      if (href && (txt.indexOf("下一頁") >= 0 || txt.indexOf("下一页") >= 0 || /_\d+_\d+\.html/i.test(href))) {
        nextSubPageUrl = this.normalizeUrl(href, this.chapterHost);
      }
    }
    doc.dispose();

    // Regex fallback if Go HTML parser skips custom amp-img attributes on a mirror
    if (images.length === 0) {
      const rx = /(?:data-src|src)=["'](https?:\/\/[^"'\s]+\/scomic\/[^"'\s]+\.(?:jpg|jpeg|png|webp)[^"'\s]*)["']/gi;
      let m;
      while ((m = rx.exec(html)) !== null) {
        addUrl(m[1]);
      }
    }

    return { images: images, nextSubPageUrl: nextSubPageUrl };
  }

  comic = {
    loadInfo: async (id) => {
      const comicId = this.extractComicId(id) || String(id || "").trim();
      if (!comicId) throw "无效漫画 ID";
      const origin = this.getBaseUrl();
      const detailUrl = origin + "/comic/" + encodeURIComponent(comicId);
      const res = await Network.get(detailUrl, this.buildHeaders(origin + "/"));
      if (res.status !== 200) {
        throw "加载漫画详情失败：HTTP " + res.status;
      }

      const doc = new HtmlDocument(res.body);
      const titleEl = doc.querySelector("h1.comics-detail__title") || doc.querySelector("h1");
      const title = this.cleanText(titleEl ? titleEl.text : comicId);

      const authorEl = doc.querySelector(".comics-detail__author");
      const author = this.cleanText(authorEl ? authorEl.text : "");

      const descEl = doc.querySelector("p.comics-detail__desc");
      const description = this.cleanText(descEl ? descEl.text : "");

      let cover = "";
      const ogImg = doc.querySelector('meta[property="og:image"]');
      if (ogImg && ogImg.attributes["content"]) {
        cover = this.normalizeUrl(ogImg.attributes["content"]);
      }
      if (!cover) {
        const posterImgs = doc.querySelectorAll(".comics-detail__poster amp-img, .de-info__cover amp-img, amp-img");
        for (let i = 0; i < posterImgs.length; i++) {
          const src = String(posterImgs[i].attributes["src"] || "").trim();
          if (src && src.indexOf("/cover/") >= 0 && src.indexOf("default_cover") < 0) {
            cover = this.normalizeUrl(src);
            break;
          }
        }
      }
      if (!cover) {
        cover = this.buildCoverUrl(comicId + ".jpg");
      }

      const tagNodes = doc.querySelectorAll(".tag-list .tag");
      const statusTags = [];
      const genreTags = [];
      for (let i = 0; i < tagNodes.length; i++) {
        let txt = this.cleanText(tagNodes[i].text).replace(/^regions\./i, "");
        if (!txt) continue;
        if (txt.indexOf("连载") >= 0 || txt.indexOf("連載") >= 0 || txt.indexOf("完结") >= 0 || txt.indexOf("完結") >= 0) {
          statusTags.push(txt);
        } else {
          genreTags.push(txt);
        }
      }

      const updateTimeEl = doc.querySelector(".supporting-text em");
      const updateTime = this.cleanText(updateTimeEl ? updateTimeEl.text : "").replace(/^\(|\)$/g, "");

      const chapters = this.parseChaptersFromDetail(doc, comicId);

      // Parse related/recommended comics at bottom of detail page
      const recommend = [];
      const seenRec = {};
      seenRec[comicId] = true;
      const recCards = doc.querySelectorAll(".recommend div.comics-card, .comics-card");
      for (let i = 0; i < recCards.length && recommend.length < 12; i++) {
        const card = recCards[i];
        const a = card.querySelector("a[href*='/comic/']");
        if (!a) continue;
        const rid = this.extractComicId(a.attributes["href"]);
        if (!rid || seenRec[rid]) continue;
        seenRec[rid] = true;
        const rTitleEl = card.querySelector("h3") || a;
        const rTitle = this.cleanText(rTitleEl.text || a.attributes["title"] || rid);
        let rCover = "";
        const rAmp = card.querySelector("amp-img");
        if (rAmp && rAmp.attributes["src"] && rAmp.attributes["src"].indexOf("default_cover") < 0) {
          rCover = this.normalizeUrl(rAmp.attributes["src"]);
        }
        if (!rCover) rCover = this.buildCoverUrl(rid + ".jpg");
        recommend.push(
          new Comic({
            id: rid,
            title: rTitle,
            cover: rCover,
          })
        );
      }

      doc.dispose();

      const tagsMap = new Map();
      if (author) tagsMap.set("厂牌/作者", [author]);
      if (statusTags.length > 0) tagsMap.set("状态", statusTags);
      if (genreTags.length > 0) tagsMap.set("标签", genreTags);

      return new ComicDetails({
        title: title,
        subTitle: author || "美漫中文",
        cover: cover,
        description: description,
        tags: tagsMap,
        chapters: chapters,
        updateTime: updateTime,
        recommend: recommend,
        url: detailUrl,
      });
    },

    loadEp: async (comicId, epId) => {
      const cid = this.extractComicId(comicId) || String(comicId || "").trim();
      const parts = String(epId || "0_0").split("_");
      const sec = parts[0] || "0";
      const slot = parts[1] || "0";
      const origin = this.getBaseUrl();
      const detailRef = origin + "/comic/" + encodeURIComponent(cid);

      let pageUrl =
        origin +
        "/user/page_direct?comic_id=" + encodeURIComponent(cid) +
        "&section_slot=" + encodeURIComponent(sec) +
        "&chapter_slot=" + encodeURIComponent(slot);

      const allImages = [];
      const seenImg = {};
      const visitedPages = {};
      const chapterPrefix = "/" + sec + "_" + slot;

      for (let step = 0; step < 20 && pageUrl; step++) {
        if (visitedPages[pageUrl]) break;
        visitedPages[pageUrl] = true;

        let res = await Network.get(pageUrl, this.buildHeaders(step === 0 ? detailRef : pageUrl));
        if (res.status !== 200 && step === 0) {
          const fallbackUrl = this.chapterHost + "/comic/chapter/" + encodeURIComponent(cid) + "/" + sec + "_" + slot + ".html";
          res = await Network.get(fallbackUrl, this.buildHeaders(detailRef));
        }
        if (res.status !== 200) {
          if (allImages.length > 0) break;
          throw "加载章节图片失败：HTTP " + res.status;
        }

        const parsed = this.parseChapterImages(res.body);
        for (let i = 0; i < parsed.images.length; i++) {
          const imgUrl = parsed.images[i];
          if (!seenImg[imgUrl]) {
            seenImg[imgUrl] = true;
            allImages.push(imgUrl);
          }
        }

        const nextUrl = parsed.nextSubPageUrl;
        // Only follow sub-pages belonging to the same chapter (e.g. 0_0_2.html), never jump into next chapter (0_1.html)
        if (nextUrl && nextUrl.indexOf(chapterPrefix + "_") >= 0 && !visitedPages[nextUrl]) {
          pageUrl = nextUrl;
        } else {
          pageUrl = "";
        }
      }

      if (allImages.length === 0) {
        throw "本话未解析到漫画图片，请尝试切换镜像域名。";
      }
      return { images: allImages };
    },

    onImageLoad: (url, comicId, epId) => {
      return {
        headers: {
          "User-Agent": this.getUserAgent(),
          "Referer": this.chapterHost + "/",
          "Accept": "image/avif,image/webp,image/apng,image/*,*/*;q=0.8",
        },
      };
    },

    onClickTag: (namespace, tag) => {
      const slug = this.mapCategoryNameToSlug(tag);
      if (namespace === "标签" && slug !== "all") {
        return {
          action: "category",
          keyword: tag,
          param: slug,
        };
      }
      return {
        action: "search",
        keyword: tag,
      };
    },
  };
}
