package comic

import (
	"context"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestWnacgComicSourceRuntimeContract(t *testing.T) {
	t.Parallel()

	scriptPath := filepath.Join("..", "..", "plugins", "comic", "wnacg.js")
	rawScript, err := os.ReadFile(scriptPath)
	if err != nil {
		t.Fatalf("read wnacg.js: %v", err)
	}

	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch {
		case r.URL.Path == "/albums-index-page-1.html":
			w.Header().Set("Content-Type", "text/html; charset=utf-8")
			_, _ = w.Write([]byte(`<!doctype html><html><body>
				<div class="gallary_wrap"><ul class="cc">
					<li class="li gallary_item">
						<div class="pic_box cate-1">
							<a href="/photos-index-aid-416854.html" title="[作者A] 測試單本">
								<img src="//t4.qy0.ru/data/t/4168/54/cover.jpg" alt="[作者A] 測試單本" />
							</a>
						</div>
						<div class="info">
							<div class="title"><a href="/photos-index-aid-416854.html" title="[作者A] 測試單本">[作者A] 測試單本</a></div>
							<div class="info_col">66張圖片，創建於2026-12-22</div>
						</div>
					</li>
				</ul></div>
				<div class="f_left paginator"><span class="thispage">1</span><a href="/albums-index-page-2.html">2</a><a href="/albums-index-page-120.html">120</a></div>
			</body></html>`))

		case r.URL.Path == "/photos-index-aid-416854.html":
			w.Header().Set("Content-Type", "text/html; charset=utf-8")
			_, _ = w.Write([]byte(`<!doctype html><html><body><div id="bodywrap">
				<h2>[作者A] 測試單本</h2>
				<div class="asTB">
					<div class="asTBcell uwthumb"><img src="////t4.qy0.ru/data/t/4168/54/cover.jpg" /></div>
					<div class="asTBcell uwconn">
						<label>分類：同人誌／漢化</label><label>頁數：2P</label><label>收藏：9</label>
						<div class="addtags"><a class="tagshow" data-tag="純愛" href="/albums-index-tag-%E7%B4%94%E6%84%9B.html">純愛</a></div>
						<p>簡介：測試作品簡介</p>
					</div>
					<div class="asTBcell uwuinfo"><a href="/albums-user-uid-1.html"><p>up01</p></a></div>
				</div>
				<div class="ar_wrap">
					<a class="ar_item" href="/photos-index-aid-413250.html" title="推薦作品">
						<div class="ar_cover"><img src="//t4.qy0.ru/data/t/4132/50/rec.webp" /></div>
						<div class="ar_title">推薦作品</div>
					</a>
				</div>
			</div></body></html>`))

		case r.URL.Path == "/photos-index-aid-416784.html":
			w.Header().Set("Content-Type", "text/html; charset=utf-8")
			_, _ = w.Write([]byte(`<!doctype html><html><body><div id="bodywrap">
				<h2>[社團B] 測試合集</h2>
				<div class="asTB">
					<div class="asTBcell uwthumb"><img src="////t4.qy0.ru/data/t/4167/84/cover.jpg" /></div>
					<div class="asTBcell uwconn">
						<label>分類：同人誌／漢化</label>
						<div class="addtags"><a class="tagshow" data-tag="合集" href="/albums-index-tag-%E5%90%88%E9%9B%86.html">合集</a></div>
						<p>簡介：合集簡介</p>
					</div>
				</div>
				<div id="sr_pub" data-total="2" data-per="12"></div>
				<div class="sr_compact">
					<a class="tagshow" data-chid="278411" href="/photos-slide-aid-278411-sid-416784.html">第1話 第一篇</a>
					<a class="tagshow" data-chid="332202" href="/photos-slide-aid-332202-sid-416784.html">第2話 第二篇</a>
				</div>
			</div></body></html>`))

		case r.URL.Path == "/photos-gallery-aid-416854.html" || r.URL.Path == "/photos-gallery-aid-278411.html":
			w.Header().Set("Content-Type", "application/javascript; charset=utf-8")
			_, _ = w.Write([]byte(`document.writeln("var fast_img_host=\"\";");
document.writeln("var imglist = [{ url: fast_img_host+\"//img5.qy0.ru/data/4168/54/001.jpg?verify=123-abc\", caption: \"[001]\"},{ url: fast_img_host+\"//img5.qy0.ru/data/4168/54/002.jpg?verify=123-def\", caption: \"[002]\"},{ url: fast_img_host+\"/themes/weitu/images/bg/shoucang.jpg\", caption: \"收藏\"}];");`))

		case r.URL.Path == "/search/":
			w.Header().Set("Content-Type", "text/html; charset=utf-8")
			_, _ = w.Write([]byte(`<!doctype html><html><body>
				<p class="result">大約有<b>50</b>項符合查詢結果</p>
				<ul><li class="li gallary_item">
					<div class="pic_box cate-1"><a href="/photos-index-aid-416784.html" title="[社團B] 測試合集"><img src="//t4.qy0.ru/data/t/4167/84/cover.jpg" /></a><span class="sr_tags"><span class="sr_ctag">合集</span></span></div>
					<div class="info"><div class="title"><a href="/photos-index-aid-416784.html">[社團B] 測試合集</a></div><div class="info_col">2話，更新於2026-12-22</div></div>
				</li></ul>
			</body></html>`))

		default:
			http.NotFound(w, r)
		}
	}))
	t.Cleanup(srv.Close)

	src, err := NewVeneraSource(string(rawScript), "https://example.com/wnacg.js", "", t.TempDir(), "", true, true)
	if err != nil {
		t.Fatalf("NewVeneraSource(wnacg.js): %v", err)
	}
	t.Cleanup(func() { _ = src.Close() })

	if err := src.SetSetting("domain", "custom"); err != nil {
		t.Fatalf("SetSetting(domain): %v", err)
	}
	if err := src.SetSetting("customDomain", srv.URL); err != nil {
		t.Fatalf("SetSetting(customDomain): %v", err)
	}

	ctx := context.Background()

	meta := src.Meta()
	if meta.Key != "wnacg" || !meta.HasExplore || !meta.HasCategory || !meta.HasSearch {
		t.Fatalf("unexpected wnacg meta: %+v", meta)
	}

	exp, err := src.Explore(ctx, 0, 1, "")
	if err != nil {
		t.Fatalf("Explore: %v", err)
	}
	if len(exp.Items) != 1 || exp.Items[0].ID != "416854" || exp.MaxPage != 120 {
		t.Fatalf("unexpected Explore result: %+v", exp)
	}

	det, err := src.LoadInfo(ctx, "416854")
	if err != nil {
		t.Fatalf("LoadInfo single: %v", err)
	}
	if det.Cover != "https://t4.qy0.ru/data/t/4168/54/cover.jpg" {
		t.Fatalf("expected normalized cover URL, got %q", det.Cover)
	}
	if len(det.Chapters) != 1 || len(det.Chapters[0].Chapters) != 1 || det.Chapters[0].Chapters[0].ID != "416854" {
		t.Fatalf("unexpected single-album chapters: %+v", det.Chapters)
	}
	if len(det.Recommend) != 1 || det.Recommend[0].ID != "413250" {
		t.Fatalf("unexpected recommendations: %+v", det.Recommend)
	}

	serDet, err := src.LoadInfo(ctx, "416784")
	if err != nil {
		t.Fatalf("LoadInfo series: %v", err)
	}
	if len(serDet.Chapters) != 1 || len(serDet.Chapters[0].Chapters) != 2 || serDet.Chapters[0].Chapters[0].ID != "278411" {
		t.Fatalf("unexpected series chapters: %+v", serDet.Chapters)
	}

	pages, err := src.LoadEp(ctx, "416854", "416854")
	if err != nil {
		t.Fatalf("LoadEp: %v", err)
	}
	if len(pages) != 2 {
		t.Fatalf("expected 2 comic pages with promo filtered, got %d (%+v)", len(pages), pages)
	}
	if !strings.Contains(pages[0].ImageKey, "?verify=123-abc") {
		t.Fatalf("expected signed ?verify token preserved, got %q", pages[0].ImageKey)
	}

	sp, err := src.Search(ctx, "測試", nil, 1, "")
	if err != nil {
		t.Fatalf("Search: %v", err)
	}
	if len(sp.Items) != 1 || sp.Items[0].ID != "416784" || sp.MaxPage != 3 {
		t.Fatalf("unexpected search result: %+v", sp)
	}
}
