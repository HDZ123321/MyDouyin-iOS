/**
 * Inkfold 漫画 (mnim.app/manga) - Venera / MyDouyin ComicSource Plugin
 * Site: https://mnim.app/manga (聚合 MangaKatana / MangaDex / MangaBat / MangaPill，收录 76,000+ 部日漫/韩漫/国漫)
 * Features:
 *   - Streaming zero-OOM scanner over /manga/catalog (76,559+ titles) + /manga/library seed overlay
 *   - Graceful fallback to /manga/library + MangaDex live search when running on older 16 MiB HTTP engines
 *   - Explore tabs: 全部热门, 日漫 Manga, 韩漫 Manhwa, 华语/国漫 Manhua, 中文专享 (繁/简), 全彩条漫
 *   - Category browsing: 类型/语种 + 20 热门题材 + 语言/连载状态/排序 (热度/话数/A-Z/Z-A) 多维筛选
 *   - Full search across primary titles, multilingual aliases (aka), and numeric Inkfold IDs
 *   - Built-in WebView unlock (account.loginWithWebview -> https://mnim.app/manga) + optional @Mnilax post auto-unlock
 *   - Dual-route chapters (Inkfold B 主线 + A MangaPill 备线) with automatic page fallback & ad-free MangaPill/MangaBat extraction
 *   - Automatic unlock-free fallback to MangaDex official API for MangaDex-backed titles (35,000+ titles incl. all zh/zh-hk)
 */

class InkfoldMnimSource extends ComicSource {
  name = "Inkfold 漫画 (mnim.app)";
  key = "mnim_inkfold";
  version = "1.0.0";
  minAppVersion = "1.0.0";
  url = "https://raw.githubusercontent.com/HDZ123321/MyDouyin/main/plugins/comic/inkfold.js";
  description = "Inkfold (mnim.app/manga) 聚合漫源：收录 76,000+ 部日漫/韩漫/国漫（整合 MangaKatana / MangaDex / MangaBat），支持热度/话数/字母排序、全彩与多题材筛选、WebView 24小时解锁及 MangaDex 免锁直读回退。";

  baseUrl = "https://mnim.app";
  mangadexBaseUrl = "https://api.mangadex.org";
  katanaCoverBase = "https://mangakatana.com/imgs/";
  pageSize = 36;

  // Per-worker in-memory cache (avoids re-downloading 18MB catalog on pagination)
  _catalogRaw = "";
  _catalogLoadedAt = 0;
  _catalogDegraded = false;
  _seedMap = null;
  _seedList = null;
  _seedLoadedAt = 0;
  _recordCache = Object.create(null);
  _fallbackMap = Object.create(null);

  account = {
    loginWithWebview: {
      url: "https://mnim.app/manga",
      checkStatus: async (url, title) => {
        return await this.checkPassUnlocked();
      },
    },
    logout: () => {
      try {
        Network.deleteCookies(this.getBaseUrl() + "/manga");
      } catch (_) {}
      this.deleteData("pass_expires");
    },
  };

  settings = {
    domain: {
      title: "站点域名",
      type: "select",
      options: [
        { value: "https://mnim.app", text: "官方主站 (mnim.app)" },
        { value: "custom", text: "使用自定义域名 / 反代" },
      ],
      default: "https://mnim.app",
    },
    customDomain: {
      title: "自定义站点域名 (选填，如 https://mnim.app)",
      type: "input",
      default: "",
    },
    imageQuality: {
      title: "MangaDex 线路画质",
      type: "select",
      options: [
        { value: "data", text: "原画高清 (data)" },
        { value: "data-saver", text: "省流压缩 (data-saver)" },
      ],
      default: "data",
    },
    postUrl: {
      title: "@Mnilax X 帖子链接 (选填，用于自动完成 24 小时解锁)",
      type: "input",
      default: "",
    },
    mangadexApi: {
      title: "MangaDex API 地址 (默认官方，一般无需修改)",
      type: "input",
      default: "https://api.mangadex.org",
    },
    unlockNow: {
      title: "检测 / 执行 24 小时阅读解锁",
      type: "callback",
      callback: async () => {
        try {
          const unlocked = await this.checkPassUnlocked();
          if (unlocked) {
            UI.showMessage("Inkfold 当前已解锁（24 小时通行证有效），可直接读取全部线路。");
            return;
          }
          const post = String(this.loadSetting("postUrl") || "").trim();
          if (!post) {
            UI.showMessage("当前未解锁 Inkfold 通行证。可在漫源管理点击「登录 / WebView 验证」打开 mnim.app/manga 完成解锁，或在此填入 @Mnilax 帖子链接；MangaDex 收录的 35,000+ 部作品（含中文）无需解锁即可直读。");
            return;
          }
          const ok = await this.autoUnlockWithPost(post);
          if (ok) {
            UI.showMessage("自动解锁成功！已获得 Inkfold 24 小时全线路访问权限。");
          } else {
            UI.showMessage("自动解锁未完成，请核对 @Mnilax 帖子链接或改用内置 WebView 验证。");
          }
        } catch (err) {
          UI.showMessage("解锁失败：" + String(err));
        }
      },
    },
    testConnection: {
      title: "检测 Inkfold 连通性",
      type: "callback",
      callback: async () => {
        const origin = this.getBaseUrl();
        try {
          const libRes = await Network.get(origin + "/manga/library", this.buildHeaders(origin + "/manga"));
          const unlocked = await this.checkPassUnlocked();
          if (libRes.status >= 200 && libRes.status < 300) {
            let catHint = "完整目录可用";
            try {
              await this.ensureCatalogRaw(false);
              catHint = this._catalogDegraded ? "兼容精选库模式 (建议更新 App 至 32MB 内核解锁 76,000+ 全库)" : "76,000+ 全量目录可用";
            } catch (_) {
              catHint = "精选库模式";
            }
            UI.showMessage("连接正常：" + origin + " | " + (unlocked ? "已解锁 24h 通行证" : "未解锁 (支持 MangaDex 免锁直读)") + " | " + catHint);
          } else {
            UI.showMessage("连接异常：" + origin + " (HTTP " + libRes.status + ")");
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
    const selected = String(this.loadSetting("domain") || "").trim();
    const custom = this.normalizeOrigin(this.loadSetting("customDomain"));
    if (selected === "custom" && custom) return custom;
    if (custom && !selected) return custom;
    if (selected && selected !== "custom") {
      return this.normalizeOrigin(selected) || this.baseUrl;
    }
    return this.baseUrl;
  }

  getMangaDexApi() {
    const custom = this.normalizeOrigin(this.loadSetting("mangadexApi"));
    return custom || this.mangadexBaseUrl;
  }

  buildHeaders(referer, extra) {
    const origin = this.getBaseUrl();
    const headers = {
      "User-Agent": this.getUserAgent(),
      "Accept": "application/json,text/html,*/*;q=0.8",
      "Accept-Language": "zh-CN,zh;q=0.9,en;q=0.8",
      "Referer": referer || (origin + "/manga"),
    };
    if (extra) {
      const keys = Object.keys(extra);
      for (let i = 0; i < keys.length; i++) {
        headers[keys[i]] = extra[keys[i]];
      }
    }
    return headers;
  }

  normalizeUrl(raw, originOverride) {
    let u = String(raw || "").trim();
    if (!u) return "";
    u = u.replace(/\\\//g, "/").replace(/&amp;/g, "&");
    if (u.indexOf("//") === 0) return "https:" + u;
    if (/^https?:\/\//i.test(u)) return u;
    const origin = originOverride || this.getBaseUrl();
    if (u.charAt(0) === "/") return origin + u;
    return origin + "/" + u;
  }

  cleanSearchKey(raw) {
    return String(raw || "")
      .toLowerCase()
      .replace(/[\s\-_.:;,!?'"`~()[\]{}<>\/\\|+*=&#@^$%]+/g, "");
  }

  providerName(code) {
    if (code === "D") return "MangaDex";
    if (code === "K") return "MangaBat";
    return "MangaKatana";
  }

  extractMangaDexUuid(pathOrUrl) {
    const s = String(pathOrUrl || "");
    const m = s.match(/\/manga\/covers\/([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})\//i);
    if (m) return m[1];
    const m2 = s.match(/uploads\.mangadex\.org\/covers\/([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})\//i);
    return m2 ? m2[1] : "";
  }

  buildCoverUrl(path, provider, seedItem) {
    const origin = this.getBaseUrl();
    const rawPath = String(path || "").trim();
    if (provider) {
      if (!rawPath) return "";
      if (/^https?:\/\//i.test(rawPath)) return rawPath;
      if (rawPath.charAt(0) === "/") return origin + rawPath;
      return origin + "/" + rawPath;
    }
    if (seedItem && seedItem.B && seedItem.B.cover) {
      return this.normalizeUrl(seedItem.B.cover, origin);
    }
    if (!rawPath) return "";
    if (/^https?:\/\//i.test(rawPath)) return rawPath;
    if (rawPath.charAt(0) === "/") return origin + rawPath;
    return this.katanaCoverBase + rawPath.replace(/^\/+/, "");
  }

  tupleToRecord(arr, seedMap) {
    if (!Array.isArray(arr) || arr.length < 2) return null;
    const id = String(arr[0] != null ? arr[0] : "").trim();
    const name = String(arr[1] != null ? arr[1] : "").trim();
    if (!id || !name) return null;
    const path = String(arr[2] || "");
    const tags = Array.isArray(arr[3]) ? arr[3].map((t) => String(t)) : [];
    const kind = String(arr[4] || "Manga");
    const status = String(arr[5] || "");
    const seed = seedMap && seedMap[id] ? seedMap[id] : null;
    const seedNums = seed && seed.B && Array.isArray(seed.B.nums) ? seed.B.nums : null;
    const ch = (seedNums && seedNums.length > 0 ? String(seedNums[seedNums.length - 1]) : String(arr[6] || ""));
    const pop = Number(arr[7]) || 0;
    const aka = Array.isArray(arr[8]) ? arr[8].map((a) => String(a)) : [];
    const providerCode = arr.length > 9 && arr[9] ? String(arr[9]) : "";
    const lang = arr.length > 10 && arr[10] ? String(arr[10]).toLowerCase() : "en";
    const cover = this.buildCoverUrl(path, providerCode, seed);
    const mdUuid = this.extractMangaDexUuid(path) || this.extractMangaDexUuid(cover);

    const rec = {
      id: id,
      name: name,
      path: path,
      cover: cover,
      tags: tags,
      kind: kind,
      status: status,
      ch: ch,
      pop: pop,
      aka: aka,
      providerCode: providerCode,
      provider: this.providerName(providerCode),
      lang: lang,
      mdUuid: mdUuid,
      seed: seed,
    };
    this._recordCache[id] = rec;
    return rec;
  }

  seedItemToRecord(item) {
    if (!item || !item.id) return null;
    const id = String(item.id);
    const name = String(item.name || id);
    const bNums = item.B && Array.isArray(item.B.nums) ? item.B.nums : [];
    const cover = item.B && item.B.cover ? this.normalizeUrl(item.B.cover) : "";
    const rec = {
      id: id,
      name: name,
      path: cover,
      cover: cover,
      tags: ["Manga"],
      kind: "Manga",
      status: "",
      ch: bNums.length > 0 ? String(bNums[bNums.length - 1]) : "",
      pop: 0,
      aka: [],
      providerCode: "",
      provider: "MangaKatana",
      lang: (item.B && item.B.language ? String(item.B.language) : "en").toLowerCase(),
      mdUuid: this.extractMangaDexUuid(cover),
      seed: item,
    };
    this._recordCache[id] = rec;
    return rec;
  }

  recordToComic(rec) {
    const parts = [];
    if (rec.kind) parts.push(this.translateKind(rec.kind));
    if (rec.lang && rec.lang !== "en") parts.push(rec.lang.toUpperCase());
    if (rec.provider) parts.push(rec.provider);
    if (rec.ch) parts.push("Ch." + rec.ch);
    const descParts = [];
    if (rec.status) descParts.push(this.translateStatus(rec.status));
    if (rec.pop > 0) descParts.push("热度 " + rec.pop);
    return new Comic({
      id: rec.id,
      title: rec.name,
      subTitle: parts.join(" · "),
      cover: rec.cover,
      tags: rec.tags.slice(0, 6),
      description: descParts.join(" · "),
      language: rec.lang,
    });
  }

  translateKind(kind) {
    if (kind === "Manga") return "日漫";
    if (kind === "Manhwa") return "韩漫";
    if (kind === "Manhua") return "国漫";
    return kind || "漫画";
  }

  translateStatus(status) {
    if (status === "Ongoing") return "连载中";
    if (status === "Completed") return "已完结";
    if (status === "Hiatus") return "休刊中";
    if (status === "Cancelled") return "已停刊";
    return status || "";
  }

  async ensureLibrary(force) {
    const now = Date.now();
    if (!force && this._seedMap && (now - this._seedLoadedAt) < 600000) {
      return this._seedMap;
    }
    const origin = this.getBaseUrl();
    const res = await Network.get(origin + "/manga/library", this.buildHeaders(origin + "/manga"));
    const map = Object.create(null);
    const list = [];
    if (res.status >= 200 && res.status < 300 && res.body) {
      try {
        const parsed = JSON.parse(res.body);
        if (Array.isArray(parsed)) {
          for (let i = 0; i < parsed.length; i++) {
            const it = parsed[i];
            if (it && it.id != null) {
              const sid = String(it.id);
              map[sid] = it;
              list.push(it);
            }
          }
        }
      } catch (_) {}
    }
    this._seedMap = map;
    this._seedList = list;
    this._seedLoadedAt = now;
    return map;
  }

  async ensureCatalogRaw(force) {
    const now = Date.now();
    if (!force && this._catalogRaw && (now - this._catalogLoadedAt) < 600000) {
      return this._catalogRaw;
    }
    await this.ensureLibrary(force);
    const origin = this.getBaseUrl();
    try {
      const res = await Network.get(origin + "/manga/catalog", this.buildHeaders(origin + "/manga"));
      if (res.status >= 200 && res.status < 300 && res.body && res.body.charAt(0) === "[") {
        this._catalogRaw = res.body;
        this._catalogLoadedAt = now;
        this._catalogDegraded = false;
        return this._catalogRaw;
      }
      throw new Error("HTTP " + res.status);
    } catch (err) {
      // Older clients with a 16 MiB body cap fail on the 18.6 MB full catalog; fall back smoothly to /manga/library.
      this._catalogRaw = "";
      this._catalogDegraded = true;
      this._catalogLoadedAt = now;
      return "";
    }
  }

  /**
   * Zero-OOM streaming top-level tuple scanner for /manga/catalog.
   * Walks the outer JSON array character-by-character and yields each raw `[...]`
   * entry slice without ever calling JSON.parse on the entire 18.6 MB payload.
   */
  forEachCatalogSlice(raw, visitor) {
    const len = raw.length;
    let i = 0;
    while (i < len && raw.charCodeAt(i) !== 91) i++; // '['
    i++; // enter outer array

    let depth = 0;
    let inStr = false;
    let escape = false;
    let start = -1;

    for (; i < len; i++) {
      const c = raw.charCodeAt(i);
      if (inStr) {
        if (escape) {
          escape = false;
        } else if (c === 92) { // '\'
          escape = true;
        } else if (c === 34) { // '"'
          inStr = false;
        }
        continue;
      }
      if (c === 34) { // '"'
        inStr = true;
        continue;
      }
      if (c === 91) { // '['
        if (depth === 0) start = i;
        depth++;
      } else if (c === 93) { // ']'
        if (depth === 0) break; // end of outer array
        depth--;
        if (depth === 0 && start >= 0) {
          const stop = visitor(raw.slice(start, i + 1), start, i + 1);
          start = -1;
          if (stop === false) return;
        }
      }
    }
  }

  matchesFilter(rec, filter) {
    if (!rec) return false;
    if (filter.kind && filter.kind !== "all" && rec.kind !== filter.kind) return false;
    if (filter.status && filter.status !== "all" && rec.status !== filter.status) return false;
    if (filter.lang && filter.lang !== "all") {
      if (filter.lang === "zh") {
        if (rec.lang !== "zh" && rec.lang !== "zh-hk" && rec.lang !== "zh-cn" && rec.lang !== "zh-tw") return false;
      } else if (rec.lang !== filter.lang) {
        return false;
      }
    }
    if (filter.tag && filter.tag !== "all") {
      if (filter.tag === "__color__") {
        if (rec.tags.indexOf("Full Color") < 0 && rec.tags.indexOf("Official Colored") < 0 && rec.tags.indexOf("Fan Colored") < 0 && rec.tags.indexOf("Long Strip") < 0) {
          return false;
        }
      } else if (rec.tags.indexOf(filter.tag) < 0) {
        return false;
      }
    }
    if (filter.queryKey) {
      if (rec.id === filter.rawQuery) return true;
      const haystack = this.cleanSearchKey(rec.name + "|" + rec.aka.join("|"));
      if (haystack.indexOf(filter.queryKey) < 0) return false;
    }
    return true;
  }

  /**
   * Fast substring pre-check before JSON.parse so full-catalog scans stay well
   * under ~30 ms and allocate almost zero short-lived JS objects.
   */
  quickSliceMayMatch(slice, filter) {
    if (filter.kind && filter.kind !== "all" && slice.indexOf('"' + filter.kind + '"') < 0) {
      return false;
    }
    if (filter.status && filter.status !== "all" && slice.indexOf('"' + filter.status + '"') < 0) {
      return false;
    }
    if (filter.lang && filter.lang !== "all" && filter.lang !== "en") {
      if (filter.lang === "zh") {
        if (slice.indexOf('"zh') < 0) return false;
      } else if (slice.indexOf('"' + filter.lang + '"') < 0) {
        return false;
      }
    }
    if (filter.tag && filter.tag !== "all") {
      if (filter.tag === "__color__") {
        if (slice.indexOf("Color") < 0 && slice.indexOf("Long Strip") < 0) return false;
      } else if (slice.indexOf('"' + filter.tag + '"') < 0) {
        return false;
      }
    }
    if (filter.rawQueryLower) {
      // Only ASCII/Latin/digits can safely pre-filter against raw JSON (non-ASCII may be \uXXXX escaped)
      if (/^[a-z0-9]+$/.test(filter.rawQueryLower)) {
        if (slice.toLowerCase().indexOf(filter.rawQueryLower) < 0) return false;
      }
    }
    return true;
  }

  async queryCatalog(filter, page) {
    const pageNum = page > 0 ? page : 1;
    const sort = filter.sort || "popular";
    const raw = await this.ensureCatalogRaw(false);
    const seedMap = this._seedMap || Object.create(null);

    if (!raw) {
      // Degraded 16 MiB mode: use /manga/library + optional MangaDex live fallback for zh/search
      const fallbackItems = [];
      const seedList = this._seedList || [];
      for (let i = 0; i < seedList.length; i++) {
        const rec = this.seedItemToRecord(seedList[i]);
        if (this.matchesFilter(rec, filter)) {
          fallbackItems.push(this.recordToComic(rec));
        }
      }
      if (fallbackItems.length === 0 && (filter.rawQuery || filter.lang === "zh")) {
        const mdComics = await this.searchMangaDexFallback(filter.rawQuery || "", filter.lang || "all", pageNum);
        if (mdComics.comics.length > 0) return mdComics;
      }
      return {
        comics: fallbackItems,
        maxPage: 1,
      };
    }

    const startIdx = (pageNum - 1) * this.pageSize;
    const endIdx = startIdx + this.pageSize;

    // Fast path: catalog is already pre-sorted by MAL popularity ("popular")
    if (sort === "popular") {
      const pageComics = [];
      let totalMatched = 0;
      this.forEachCatalogSlice(raw, (slice) => {
        if (!this.quickSliceMayMatch(slice, filter)) return;
        let arr;
        try {
          arr = JSON.parse(slice);
        } catch (_) {
          return;
        }
        const rec = this.tupleToRecord(arr, seedMap);
        if (!this.matchesFilter(rec, filter)) return;
        if (totalMatched >= startIdx && totalMatched < endIdx) {
          pageComics.push(this.recordToComic(rec));
        }
        totalMatched++;
      });
      const maxPage = Math.max(1, Math.ceil(totalMatched / this.pageSize));
      return { comics: pageComics, maxPage: maxPage };
    }

    // Sorted path (ch / az / za): keep only lightweight {start, end, key} offsets
    const entries = [];
    this.forEachCatalogSlice(raw, (slice, sPos, ePos) => {
      if (!this.quickSliceMayMatch(slice, filter)) return;
      let arr;
      try {
        arr = JSON.parse(slice);
      } catch (_) {
        return;
      }
      const rec = this.tupleToRecord(arr, seedMap);
      if (!this.matchesFilter(rec, filter)) return;
      entries.push({
        s: sPos,
        e: ePos,
        k: sort === "ch" ? (parseFloat(rec.ch) || 0) : rec.name.toLowerCase(),
      });
    });

    if (sort === "ch") {
      entries.sort((a, b) => b.k - a.k);
    } else if (sort === "za") {
      entries.sort((a, b) => (a.k < b.k ? 1 : a.k > b.k ? -1 : 0));
    } else {
      entries.sort((a, b) => (a.k < b.k ? -1 : a.k > b.k ? 1 : 0));
    }

    const pageComics = [];
    const sliceEnd = Math.min(endIdx, entries.length);
    for (let i = startIdx; i < sliceEnd; i++) {
      try {
        const arr = JSON.parse(raw.slice(entries[i].s, entries[i].e));
        const rec = this.tupleToRecord(arr, seedMap);
        if (rec) pageComics.push(this.recordToComic(rec));
      } catch (_) {}
    }
    const maxPage = Math.max(1, Math.ceil(entries.length / this.pageSize));
    return { comics: pageComics, maxPage: maxPage };
  }

  async findRecordById(id) {
    const targetId = String(id || "").trim();
    if (!targetId) return null;
    if (this._recordCache[targetId]) return this._recordCache[targetId];

    const seedMap = await this.ensureLibrary(false);
    const raw = await this.ensureCatalogRaw(false);
    if (raw) {
      const needle = '["' + targetId + '",';
      const idx = raw.indexOf(needle);
      if (idx >= 0) {
        let found = null;
        this.forEachCatalogSlice("[" + raw.slice(idx, Math.min(raw.length, idx + 4096)) + "]", (slice) => {
          try {
            const arr = JSON.parse(slice);
            if (Array.isArray(arr) && String(arr[0]) === targetId) {
              found = this.tupleToRecord(arr, seedMap);
            }
          } catch (_) {}
          return false;
        });
        if (found) return found;
      }
    }
    if (seedMap[targetId]) {
      return this.seedItemToRecord(seedMap[targetId]);
    }
    return null;
  }

  async findRecommendations(rec, limit) {
    const maxCount = limit || 8;
    const raw = await this.ensureCatalogRaw(false);
    if (!raw || !rec) return [];
    const seedMap = this._seedMap || Object.create(null);
    const primaryTag = rec.tags.find((t) => t !== "Manga" && t !== "Manhwa" && t !== "Manhua") || "";
    const results = [];
    this.forEachCatalogSlice(raw, (slice) => {
      if (results.length >= maxCount) return false;
      if (rec.kind && slice.indexOf('"' + rec.kind + '"') < 0) return;
      if (primaryTag && slice.indexOf('"' + primaryTag + '"') < 0) return;
      let arr;
      try {
        arr = JSON.parse(slice);
      } catch (_) {
        return;
      }
      if (!Array.isArray(arr) || String(arr[0]) === rec.id) return;
      const cand = this.tupleToRecord(arr, seedMap);
      if (!cand) return;
      results.push(this.recordToComic(cand));
    });
    return results;
  }

  // MARK: - 24-hour Pass Gate (/manga/pass/*)

  async sleepMs(ms) {
    const delay = Math.max(0, Math.min(Number(ms) || 0, 10000));
    if (delay <= 0) return;
    if (typeof setTimeout === "function") {
      await new Promise((resolve) => setTimeout(resolve, delay));
    }
  }

  async passCall(action, body, extraHeaders) {
    const origin = this.getBaseUrl();
    const url = origin + "/manga/pass/" + action;
    const headers = this.buildHeaders(origin + "/manga", Object.assign({
      "X-Doom": "1",
      "Origin": origin,
    }, extraHeaders || {}));
    if (body != null) {
      headers["Content-Type"] = "application/json";
      const res = await Network.post(url, headers, JSON.stringify(body));
      let parsed = {};
      try { parsed = JSON.parse(res.body || "{}"); } catch (_) {}
      return { status: res.status, data: parsed };
    }
    const res = await Network.get(url, headers);
    let parsed = {};
    try { parsed = JSON.parse(res.body || "{}"); } catch (_) {}
    return { status: res.status, data: parsed };
  }

  async checkPassUnlocked() {
    try {
      const r = await this.passCall("state", null);
      if (r.status >= 200 && r.status < 300 && r.data && r.data.step === 3) {
        if (r.data.expires) {
          this.saveData("pass_expires", Number(r.data.expires) * 1000);
        }
        return true;
      }
    } catch (_) {}
    return false;
  }

  async autoUnlockWithPost(postUrl) {
    const post = String(postUrl || "").trim();
    if (!post) return false;
    const step1 = await this.passCall("post", { post: post });
    if (step1.status < 200 || step1.status >= 300) return false;
    if (step1.data && step1.data.step === 3) {
      if (step1.data.expires) this.saveData("pass_expires", Number(step1.data.expires) * 1000);
      return true;
    }
    const visitKey = step1.data && step1.data.key ? String(step1.data.key) : "";
    if (!visitKey) return false;
    const trip = String(createUuid() || "").replace(/-/g, "").slice(0, 24) || "0123456789abcdef01234567";
    const step2 = await this.passCall("visit", {}, { "X-Visit": visitKey, "X-Trip": trip });
    if (step2.status < 200 || step2.status >= 300) return false;
    if (step2.data && step2.data.step === 3) {
      if (step2.data.expires) this.saveData("pass_expires", Number(step2.data.expires) * 1000);
      return true;
    }
    const attempt = (step2.data && step2.data.attempt) ? String(step2.data.attempt) : trip;
    const waitMs = (step2.data && step2.data.waitMs) ? Number(step2.data.waitMs) : 5200;
    await this.sleepMs(waitMs + 250);
    const step3 = await this.passCall("return", {}, { "X-Visit": visitKey, "X-Trip": attempt, "X-Return": "auto" });
    if (step3.status >= 200 && step3.status < 300 && step3.data && step3.data.step === 3) {
      if (step3.data.expires) this.saveData("pass_expires", Number(step3.data.expires) * 1000);
      return true;
    }
    return false;
  }

  // MARK: - MangaDex Unlock-Free Fallback

  async searchMangaDexFallback(keyword, langFilter, page) {
    const api = this.getMangaDexApi();
    const limit = 24;
    const offset = Math.max(0, (page - 1) * limit);
    const params = [
      "limit=" + limit,
      "offset=" + offset,
      "includes[]=cover_art",
      "order[followedCount]=desc",
      "contentRating[]=safe",
      "contentRating[]=suggestive",
      "contentRating[]=erotica",
    ];
    if (keyword) {
      params.push("title=" + encodeURIComponent(keyword));
    }
    if (langFilter === "zh") {
      params.push("availableTranslatedLanguage[]=zh");
      params.push("availableTranslatedLanguage[]=zh-hk");
    } else if (langFilter && langFilter !== "all") {
      params.push("availableTranslatedLanguage[]=" + encodeURIComponent(langFilter));
    }
    const res = await Network.get(api + "/manga?" + params.join("&"), {
      "User-Agent": "Venera/v1.5.0",
      "Accept": "application/json",
    });
    if (res.status < 200 || res.status >= 300 || !res.body) {
      return { comics: [], maxPage: 1 };
    }
    const data = JSON.parse(res.body);
    const list = Array.isArray(data.data) ? data.data : [];
    const comics = [];
    for (let i = 0; i < list.length; i++) {
      const m = list[i];
      if (!m || !m.id) continue;
      const attrs = m.attributes || {};
      const titles = attrs.title || {};
      const title = titles["zh"] || titles["zh-hk"] || titles["en"] || titles["ja-ro"] || Object.values(titles)[0] || m.id;
      let cover = "";
      const rels = Array.isArray(m.relationships) ? m.relationships : [];
      for (let j = 0; j < rels.length; j++) {
        if (rels[j] && rels[j].type === "cover_art" && rels[j].attributes && rels[j].attributes.fileName) {
          cover = "https://uploads.mangadex.org/covers/" + m.id + "/" + rels[j].attributes.fileName + ".256.jpg";
          break;
        }
      }
      const cid = "md:" + m.id;
      this._recordCache[cid] = {
        id: cid,
        name: String(title),
        path: cover,
        cover: cover,
        tags: [],
        kind: "Manga",
        status: String(attrs.status || ""),
        ch: "",
        pop: 0,
        aka: [],
        providerCode: "D",
        provider: "MangaDex",
        lang: langFilter === "zh" ? "zh" : "en",
        mdUuid: m.id,
        seed: null,
      };
      comics.push(
        new Comic({
          id: cid,
          title: String(title),
          subTitle: "MangaDex 免锁直连",
          cover: cover,
        })
      );
    }
    const total = Number(data.total) || comics.length;
    return {
      comics: comics,
      maxPage: Math.max(1, Math.ceil(total / limit)),
    };
  }

  async resolveMangaDexUuidByTitle(title) {
    if (!title) return "";
    const api = this.getMangaDexApi();
    const url = api + "/manga?limit=5&title=" + encodeURIComponent(title) + "&order[relevance]=desc&contentRating[]=safe&contentRating[]=suggestive&contentRating[]=erotica";
    try {
      const res = await Network.get(url, { "User-Agent": "Venera/v1.5.0", "Accept": "application/json" });
      if (res.status < 200 || res.status >= 300 || !res.body) return "";
      const payload = JSON.parse(res.body);
      const list = Array.isArray(payload.data) ? payload.data : [];
      if (list.length === 0) return "";
      const wanted = this.cleanSearchKey(title);
      for (let i = 0; i < list.length; i++) {
        const attrs = list[i].attributes || {};
        const titles = attrs.title || {};
        const vals = Object.values(titles);
        for (let j = 0; j < vals.length; j++) {
          if (this.cleanSearchKey(vals[j]) === wanted) return String(list[i].id);
        }
      }
      return String(list[0].id || "");
    } catch (_) {
      return "";
    }
  }

  async loadMangaDexChapters(uuid, preferredLang) {
    if (!uuid) return null;
    const api = this.getMangaDexApi();
    const url =
      api + "/manga/" + encodeURIComponent(uuid) +
      "/feed?limit=500&order[chapter]=asc&order[volume]=asc" +
      "&contentRating[]=safe&contentRating[]=suggestive&contentRating[]=erotica&contentRating[]=pornographic";
    try {
      const res = await Network.get(url, { "User-Agent": "Venera/v1.5.0", "Accept": "application/json" });
      if (res.status < 200 || res.status >= 300 || !res.body) return null;
      const payload = JSON.parse(res.body);
      const list = Array.isArray(payload.data) ? payload.data : [];
      const byLang = Object.create(null);

      for (let i = 0; i < list.length; i++) {
        const ch = list[i];
        const attrs = ch && ch.attributes ? ch.attributes : null;
        if (!ch || !ch.id || !attrs) continue;
        if (attrs.externalUrl || attrs.isUnavailable) continue;
        if ((Number(attrs.pages) || 0) <= 0) continue;

        const lang = String(attrs.translatedLanguage || "en").toLowerCase();
        if (!byLang[lang]) byLang[lang] = [];
        const chNum = attrs.chapter != null && String(attrs.chapter) !== "" ? String(attrs.chapter) : "Oneshot";
        const chTitle = attrs.title ? (" · " + String(attrs.title).trim()) : "";
        const label = (chNum === "Oneshot" ? "单话" : ("Ch." + chNum)) + chTitle;
        byLang[lang].push({
          id: "md:" + String(ch.id),
          num: chNum,
          title: label,
        });
      }

      const langKeys = Object.keys(byLang);
      if (langKeys.length === 0) return null;

      // Deduplicate same chapter number per language (keep first scanlation per chapter)
      const rankLang = (l) => {
        if (preferredLang && l === preferredLang) return 0;
        if (l === "zh" || l === "zh-hk") return 1;
        if (l === "en") return 2;
        if (l === "ja") return 3;
        return 4;
      };
      langKeys.sort((a, b) => rankLang(a) - rankLang(b));

      const groups = new Map();
      for (let i = 0; i < langKeys.length && groups.size < 4; i++) {
        const lk = langKeys[i];
        const seenNum = Object.create(null);
        const epMap = new Map();
        const items = byLang[lk];
        for (let j = 0; j < items.length; j++) {
          const item = items[j];
          const dedupeKey = item.num !== "Oneshot" ? item.num : item.id;
          if (seenNum[dedupeKey]) continue;
          seenNum[dedupeKey] = true;
          epMap.set(item.id, item.title);
        }
        if (epMap.size > 0) {
          groups.set("MangaDex 免锁 (" + lk.toUpperCase() + ")", epMap);
        }
      }
      return groups.size > 0 ? groups : null;
    } catch (_) {
      return null;
    }
  }

  async loadMangaDexChapterImages(chapterUuid) {
    const api = this.getMangaDexApi();
    const res = await Network.get(api + "/at-home/server/" + encodeURIComponent(chapterUuid), {
      "User-Agent": "Venera/v1.5.0",
      "Accept": "application/json",
    });
    if (res.status < 200 || res.status >= 300 || !res.body) {
      throw "MangaDex 拉取章节图片失败：HTTP " + res.status;
    }
    const payload = JSON.parse(res.body);
    const baseUrl = String(payload.baseUrl || "").replace(/\/+$/, "");
    const ch = payload.chapter || {};
    const hash = String(ch.hash || "");
    const preferSaver = String(this.loadSetting("imageQuality") || "data") === "data-saver";
    let files = preferSaver && Array.isArray(ch.dataSaver) && ch.dataSaver.length > 0 ? ch.dataSaver : ch.data;
    let folder = preferSaver && Array.isArray(ch.dataSaver) && ch.dataSaver.length > 0 ? "data-saver" : "data";
    if (!Array.isArray(files) || files.length === 0) {
      files = Array.isArray(ch.dataSaver) ? ch.dataSaver : [];
      folder = "data-saver";
    }
    if (!baseUrl || !hash || files.length === 0) {
      throw "MangaDex 本话暂无可用图片。";
    }
    const images = [];
    for (let i = 0; i < files.length; i++) {
      images.push(baseUrl + "/" + folder + "/" + hash + "/" + files[i]);
    }
    return images;
  }

  extractExternalReaderImages(html, pageUrl) {
    const images = [];
    const seen = Object.create(null);
    const originMatch = String(pageUrl || "").match(/^(https?:\/\/[^/]+)/i);
    const origin = originMatch ? originMatch[1] : this.getBaseUrl();

    const add = (raw) => {
      const u = this.normalizeUrl(raw, origin);
      if (!u) return;
      if (/(?:logo|favicon|avatar|banner|icon|spinner|loading|ads?\/|doubleclick)/i.test(u)) return;
      if (!/\.(?:jpg|jpeg|png|webp|avif)(?:\?|$)/i.test(u)) return;
      if (seen[u]) return;
      seen[u] = true;
      images.push(u);
    };

    const doc = new HtmlDocument(html);
    const selectors = [
      "img.js-page",
      ".container-chapter-reader img",
      "chapter-page img",
      "picture img",
      "main img",
    ];
    for (let s = 0; s < selectors.length && images.length === 0; s++) {
      const nodes = doc.querySelectorAll(selectors[s]);
      for (let i = 0; i < nodes.length; i++) {
        const attrs = nodes[i].attributes || {};
        add(attrs["data-src"] || attrs["data-original"] || attrs["src"]);
      }
    }
    doc.dispose();

    if (images.length === 0) {
      const rx = /(?:data-src|data-original|src)=["'](https?:\/\/[^"'\s]+\.(?:jpg|jpeg|png|webp|avif)[^"'\s]*)["']/gi;
      let m;
      while ((m = rx.exec(html)) !== null) {
        add(m[1]);
      }
    }
    return images;
  }

  // MARK: - Explore / Category / Search / Comic

  explore = [
    {
      title: "全部热门",
      type: "multiPageComicList",
      load: async (page) => {
        return await this.queryCatalog({ kind: "all", sort: "popular" }, page);
      },
    },
    {
      title: "日漫 Manga",
      type: "multiPageComicList",
      load: async (page) => {
        return await this.queryCatalog({ kind: "Manga", sort: "popular" }, page);
      },
    },
    {
      title: "韩漫 Manhwa",
      type: "multiPageComicList",
      load: async (page) => {
        return await this.queryCatalog({ kind: "Manhwa", sort: "popular" }, page);
      },
    },
    {
      title: "国漫 Manhua",
      type: "multiPageComicList",
      load: async (page) => {
        return await this.queryCatalog({ kind: "Manhua", sort: "popular" }, page);
      },
    },
    {
      title: "中文专享",
      type: "multiPageComicList",
      load: async (page) => {
        return await this.queryCatalog({ kind: "all", lang: "zh", sort: "popular" }, page);
      },
    },
    {
      title: "全彩条漫",
      type: "multiPageComicList",
      load: async (page) => {
        return await this.queryCatalog({ kind: "all", tag: "__color__", sort: "popular" }, page);
      },
    },
  ];

  category = {
    title: "Inkfold 分类",
    parts: [
      {
        name: "类型与专区",
        type: "fixed",
        categories: [
          "全部作品",
          "日漫 Manga",
          "韩漫 Manhwa",
          "国漫 Manhua",
          "中文漫画 (简/繁)",
          "全彩 / 条漫",
          "已完结佳作",
          "连载热门",
          "短篇 Oneshot",
        ],
        categoryParams: [
          "kind:all",
          "kind:Manga",
          "kind:Manhwa",
          "kind:Manhua",
          "lang:zh",
          "tag:__color__",
          "status:Completed",
          "status:Ongoing",
          "tag:Oneshot",
        ],
        itemType: "category",
      },
      {
        name: "热门题材 (Genres)",
        type: "fixed",
        categories: [
          "动作 Action",
          "冒险 Adventure",
          "恋爱 Romance",
          "喜剧 Comedy",
          "剧情 Drama",
          "奇幻 Fantasy",
          "科幻 Sci-Fi",
          "悬疑 Mystery",
          "恐怖 Horror",
          "心理 Psychological",
          "超自然 Supernatural",
          "校园 School Life",
          "日常 Slice of Life",
          "异世界 Isekai",
          "少年 Shounen",
          "青年 Seinen",
          "少女 Shoujo",
          "武侠格斗 Martial Arts",
          "历史 Historical",
          "运动 Sports",
        ],
        categoryParams: [
          "tag:Action",
          "tag:Adventure",
          "tag:Romance",
          "tag:Comedy",
          "tag:Drama",
          "tag:Fantasy",
          "tag:Sci-Fi",
          "tag:Mystery",
          "tag:Horror",
          "tag:Psychological",
          "tag:Supernatural",
          "tag:School Life",
          "tag:Slice of Life",
          "tag:Isekai",
          "tag:Shounen",
          "tag:Seinen",
          "tag:Shoujo",
          "tag:Martial Arts",
          "tag:Historical",
          "tag:Sports",
        ],
        itemType: "category",
      },
    ],
    enableRankingPage: false,
  };

  categoryComics = {
    load: async (category, param, options, page) => {
      const langOpt = (options && options[0]) ? String(options[0]) : "all";
      const statusOpt = (options && options[1]) ? String(options[1]) : "all";
      const sortOpt = (options && options[2]) ? String(options[2]) : "popular";

      const filter = {
        kind: "all",
        lang: langOpt,
        status: statusOpt,
        tag: "all",
        sort: sortOpt,
      };

      const p = String(param || "").trim();
      if (p.indexOf("kind:") === 0) {
        filter.kind = p.slice(5);
      } else if (p.indexOf("lang:") === 0) {
        filter.lang = p.slice(5);
      } else if (p.indexOf("status:") === 0) {
        filter.status = p.slice(7);
      } else if (p.indexOf("tag:") === 0) {
        filter.tag = p.slice(4);
      } else if (category && category !== "全部作品") {
        filter.tag = category;
      }

      return await this.queryCatalog(filter, page);
    },
    optionList: [
      {
        label: "语言",
        options: [
          "all-全部语言",
          "zh-中文 (简/繁)",
          "en-English",
          "ja-日本語",
          "ko-한국어",
        ],
        default: "all",
      },
      {
        label: "状态",
        options: [
          "all-全部状态",
          "Ongoing-连载中",
          "Completed-已完结",
          "Hiatus-休刊中",
        ],
        default: "all",
      },
      {
        label: "排序",
        options: [
          "popular-最热门",
          "ch-章节最多",
          "az-标题 A-Z",
          "za-标题 Z-A",
        ],
        default: "popular",
      },
    ],
  };

  search = {
    load: async (keyword, options, page) => {
      const kw = String(keyword || "").trim();
      const kindOpt = (options && options[0]) ? String(options[0]) : "all";
      const langOpt = (options && options[1]) ? String(options[1]) : "all";
      const sortOpt = (options && options[2]) ? String(options[2]) : "popular";
      return await this.queryCatalog(
        {
          kind: kindOpt,
          lang: langOpt,
          sort: sortOpt,
          rawQuery: kw,
          rawQueryLower: kw.toLowerCase(),
          queryKey: this.cleanSearchKey(kw),
        },
        page
      );
    },
    optionList: [
      {
        label: "类型",
        options: [
          "all-全部类型",
          "Manga-日漫",
          "Manhwa-韩漫",
          "Manhua-国漫",
        ],
        default: "all",
      },
      {
        label: "语言",
        options: [
          "all-全部语言",
          "zh-中文 (简/繁)",
          "en-English",
        ],
        default: "all",
      },
      {
        label: "排序",
        options: [
          "popular-最热门",
          "ch-章节最多",
          "az-标题 A-Z",
        ],
        default: "popular",
      },
    ],
  };

  comic = {
    loadInfo: async (id) => {
      const rawId = String(id || "").trim();
      if (!rawId) throw "无效作品 ID";
      const origin = this.getBaseUrl();

      // Direct MangaDex ID from degraded fallback search
      if (rawId.indexOf("md:") === 0) {
        const mdUuid = rawId.slice(3);
        const rec = this._recordCache[rawId] || { id: rawId, name: mdUuid, cover: "", tags: [], kind: "Manga", status: "", lang: "zh", provider: "MangaDex", mdUuid: mdUuid, aka: [] };
        const mdChapters = await this.loadMangaDexChapters(mdUuid, rec.lang);
        return new ComicDetails({
          id: rawId,
          title: rec.name,
          subTitle: "MangaDex 免锁直连",
          cover: rec.cover,
          description: "由 Inkfold 漫源通过 MangaDex 公开接口免锁加载。",
          tags: { "来源": ["MangaDex"] },
          chapters: mdChapters || new Map(),
          url: "https://mangadex.org/title/" + mdUuid,
        });
      }

      const rec = (await this.findRecordById(rawId)) || {
        id: rawId,
        name: "Inkfold #" + rawId,
        path: "",
        cover: "",
        tags: [],
        kind: "Manga",
        status: "",
        ch: "",
        pop: 0,
        aka: [],
        providerCode: "",
        provider: "MangaKatana",
        lang: "en",
        mdUuid: "",
        seed: null,
      };

      // 1. Try native Inkfold /manga/book/<id>
      let bookData = null;
      let locked = false;
      const fetchBook = async () => {
        const res = await Network.get(
          origin + "/manga/book/" + encodeURIComponent(rawId),
          this.buildHeaders(origin + "/manga", { "X-Doom": "1" })
        );
        if (res.status === 403 || res.status === 401) {
          locked = true;
          return null;
        }
        if (res.status >= 200 && res.status < 300 && res.body) {
          try {
            const parsed = JSON.parse(res.body);
            if (parsed && parsed.B && Array.isArray(parsed.B.nums)) return parsed;
          } catch (_) {}
        }
        return null;
      };

      bookData = await fetchBook();
      if (!bookData && locked) {
        const postUrl = String(this.loadSetting("postUrl") || "").trim();
        if (postUrl) {
          const ok = await this.autoUnlockWithPost(postUrl);
          if (ok) {
            locked = false;
            bookData = await fetchBook();
          }
        }
      }

      let chapters = new Map();
      let modeHint = "";

      if (bookData && bookData.B && Array.isArray(bookData.B.nums) && bookData.B.nums.length > 0) {
        const bGroup = new Map();
        const bLabels = bookData.B.labels || {};
        for (let i = 0; i < bookData.B.nums.length; i++) {
          const num = String(bookData.B.nums[i]);
          const label = bLabels[num] ? String(bLabels[num]) : ("Ch. " + num);
          bGroup.set("B:" + num, label);
        }
        chapters.set("Inkfold · " + (rec.provider || "MangaKatana"), bGroup);

        if (bookData.A && Array.isArray(bookData.A.nums) && bookData.A.nums.length > 0) {
          const aGroup = new Map();
          const aLabels = bookData.A.labels || {};
          for (let i = 0; i < bookData.A.nums.length; i++) {
            const num = String(bookData.A.nums[i]);
            const label = aLabels[num] ? String(aLabels[num]) : ("Ch. " + num);
            aGroup.set("A:" + num, label);
          }
          chapters.set("Inkfold 备用 · MangaPill", aGroup);
        }
        if (bookData.B.cover && !rec.cover) {
          rec.cover = this.normalizeUrl(bookData.B.cover, origin);
        }
      } else {
        // 2. Unlock-free fallback via MangaDex (zero lock, works directly on D/K UUIDs or title match)
        let uuid = rec.mdUuid;
        if (!uuid && rec.name) {
          uuid = await this.resolveMangaDexUuidByTitle(rec.name);
        }
        if (uuid) {
          const mdGroups = await this.loadMangaDexChapters(uuid, rec.lang);
          if (mdGroups && mdGroups.size > 0) {
            chapters = mdGroups;
            modeHint = "【当前使用免解锁 MangaDex 线路；如需完整 Inkfold / MangaKatana 线路，请在漫源管理点击「登录 / WebView 验证」解锁 24 小时通行证】";
          }
        }
        if (chapters.size === 0) {
          modeHint = "【Inkfold 该作品当前需 24 小时访问解锁：请前往漫源管理点击「登录 / WebView 验证」打开 mnim.app/manga 完成两步解锁，或在漫源设置填入 @Mnilax 帖子链接后重试。】";
        }
      }

      const tagsMap = new Map();
      tagsMap.set("类型", [this.translateKind(rec.kind)]);
      if (rec.status) tagsMap.set("状态", [this.translateStatus(rec.status)]);
      tagsMap.set("来源", [rec.provider || "Inkfold"]);
      if (rec.lang) tagsMap.set("语言", [rec.lang.toUpperCase()]);
      const genreList = rec.tags.filter((t) => t !== "Manga" && t !== "Manhwa" && t !== "Manhua");
      if (genreList.length > 0) tagsMap.set("题材", genreList);

      const descLines = [];
      if (modeHint) descLines.push(modeHint);
      if (rec.aka && rec.aka.length > 0) {
        descLines.push("别名：" + rec.aka.slice(0, 6).join(" / "));
      }
      const statParts = [];
      if (rec.ch) statParts.push("最新至 Ch." + rec.ch);
      if (rec.pop > 0) statParts.push("MAL 热度：" + rec.pop);
      if (statParts.length > 0) descLines.push(statParts.join(" · "));

      const recommend = await this.findRecommendations(rec, 8);

      return new ComicDetails({
        id: rec.id,
        title: rec.name,
        subTitle: [this.translateKind(rec.kind), rec.provider, rec.lang.toUpperCase()].filter(Boolean).join(" · "),
        cover: rec.cover,
        description: descLines.join("\n"),
        tags: tagsMap,
        chapters: chapters,
        recommend: recommend,
        url: origin + "/manga#" + encodeURIComponent(rec.id) + "/B/1",
      });
    },

    loadEp: async (comicId, epId) => {
      const ep = String(epId || "").trim();
      if (!ep) throw "无效章节 ID";

      // Route 1: MangaDex unlock-free chapter
      if (ep.indexOf("md:") === 0) {
        const images = await this.loadMangaDexChapterImages(ep.slice(3));
        return { images: images };
      }

      // Route 2: Native Inkfold chapter (`B:<num>` or `A:<num>`)
      let srcCode = "B";
      let chapNum = ep;
      if (ep.indexOf(":") > 0) {
        const idx = ep.indexOf(":");
        srcCode = ep.slice(0, idx) || "B";
        chapNum = ep.slice(idx + 1);
      }

      const origin = this.getBaseUrl();
      const cid = String(comicId || "").trim();
      const rec = this._recordCache[cid] || null;

      // MangaPill (A) or MangaBat (K): /manga/link/<id><src>/<num> -> scrape chapter images cleanly without ads
      if (srcCode === "A" || (rec && rec.provider === "MangaBat")) {
        const linkUrl = origin + "/manga/link/" + encodeURIComponent(cid + srcCode) + "/" + encodeURIComponent(chapNum);
        const linkRes = await Network.get(linkUrl, this.buildHeaders(origin + "/manga", { "X-Doom": "1" }));
        if (linkRes.status >= 200 && linkRes.status < 300 && linkRes.body) {
          let targetUrl = "";
          try {
            const parsed = JSON.parse(linkRes.body);
            if (typeof parsed === "string") targetUrl = parsed;
          } catch (_) {
            targetUrl = String(linkRes.body).trim().replace(/^"|"$/g, "");
          }
          if (/^https?:\/\//i.test(targetUrl)) {
            const pageRes = await Network.get(targetUrl, this.buildHeaders(targetUrl));
            if (pageRes.status >= 200 && pageRes.status < 300 && pageRes.body) {
              const extImgs = this.extractExternalReaderImages(pageRes.body, targetUrl);
              if (extImgs.length > 0) return { images: extImgs };
            }
          }
        }
      }

      const pagesUrl = origin + "/manga/pages/" + encodeURIComponent(cid + srcCode) + "/" + encodeURIComponent(chapNum);
      let res = await Network.get(pagesUrl, this.buildHeaders(origin + "/manga", { "X-Doom": "1" }));
      if (res.status === 403 || res.status === 401) {
        const postUrl = String(this.loadSetting("postUrl") || "").trim();
        if (postUrl && (await this.autoUnlockWithPost(postUrl))) {
          res = await Network.get(pagesUrl, this.buildHeaders(origin + "/manga", { "X-Doom": "1" }));
        }
      }
      if (res.status === 403 || res.status === 401) {
        throw "Inkfold 24 小时通行证已过期或未解锁，请在漫源管理点击「登录 / WebView 验证」打开 mnim.app/manga 重新解锁。";
      }
      if (res.status < 200 || res.status >= 300 || !res.body) {
        throw "加载章节图片失败：HTTP " + res.status;
      }

      const payload = JSON.parse(res.body);
      let urls = [];
      let fallback = [];
      if (Array.isArray(payload)) {
        urls = payload;
      } else if (payload && typeof payload === "object") {
        urls = Array.isArray(payload.urls) ? payload.urls : [];
        fallback = Array.isArray(payload.fallback) ? payload.fallback : [];
      }

      const cleanImages = [];
      for (let i = 0; i < urls.length; i++) {
        const u = this.normalizeUrl(urls[i], origin);
        if (!u) continue;
        cleanImages.push(u);
        if (fallback[i]) {
          const fb = this.normalizeUrl(fallback[i], origin);
          if (fb && fb !== u) {
            this._fallbackMap[u] = fb;
          }
        }
      }

      if (cleanImages.length === 0) {
        throw "该章节暂未解析到有效图片。";
      }
      return { images: cleanImages };
    },

    onImageLoad: (url, comicId, epId) => {
      const u = String(url || "");
      let referer = this.getBaseUrl() + "/manga";
      if (u.indexOf("mangakatana.com") >= 0) {
        referer = "https://mangakatana.com/";
      } else if (u.indexOf("mangapill.com") >= 0 || u.indexOf("readdetectiveconan.com") >= 0) {
        referer = "https://mangapill.com/";
      } else if (u.indexOf("mangabats.com") >= 0 || u.indexOf("2xstorage.com") >= 0) {
        referer = "https://www.mangabats.com/";
      } else if (u.indexOf("mangadex") >= 0) {
        referer = "https://mangadex.org/";
      }
      const headers = {
        "User-Agent": this.getUserAgent(),
        "Referer": referer,
        "Accept": "image/avif,image/webp,image/apng,image/*,*/*;q=0.8",
      };
      const fb = this._fallbackMap[u];
      if (fb) {
        return {
          headers: headers,
          onLoadFailed: (attempt) => {
            if (attempt === 0) {
              return { url: fb, headers: headers };
            }
            return null;
          },
        };
      }
      return { headers: headers };
    },

    onThumbnailLoad: (url) => {
      const u = String(url || "");
      let referer = this.getBaseUrl() + "/manga";
      if (u.indexOf("mangakatana.com") >= 0) referer = "https://mangakatana.com/";
      else if (u.indexOf("mangadex") >= 0) referer = "https://mangadex.org/";
      return {
        headers: {
          "User-Agent": this.getUserAgent(),
          "Referer": referer,
          "Accept": "image/avif,image/webp,image/apng,image/*,*/*;q=0.8",
        },
      };
    },

    onClickTag: (namespace, tag) => {
      if (namespace === "题材") {
        return {
          action: "category",
          keyword: tag,
          param: "tag:" + tag,
        };
      }
      if (namespace === "类型") {
        const map = { "日漫": "Manga", "韩漫": "Manhwa", "国漫": "Manhua" };
        if (map[tag]) {
          return {
            action: "category",
            keyword: tag,
            param: "kind:" + map[tag],
          };
        }
      }
      return {
        action: "search",
        keyword: tag,
      };
    },
  };
}
