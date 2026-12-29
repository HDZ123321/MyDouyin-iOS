package comic

import (
	"context"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"
)

func TestMeimanComicSourceRuntimeContract(t *testing.T) {
	t.Parallel()

	scriptPath := filepath.Join("..", "..", "plugins", "comic", "meiman.js")
	rawScript, err := os.ReadFile(scriptPath)
	if err != nil {
		t.Fatalf("read meiman.js: %v", err)
	}

	var srvURL string
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch {
		case r.URL.Path == "/api/bzmhq/amp_comic_list":
			if r.URL.Query().Get("region") != "en" {
				t.Errorf("expected region=en, got %q", r.URL.Query().Get("region"))
			}
			w.Header().Set("Content-Type", "application/json; charset=utf-8")
			_, _ = w.Write([]byte(`{
				"next": "` + srvURL + `/api/bzmhq/amp_comic_list?type=all&region=en&state=all&filter=*&page=2&limit=36",
				"items": [
					{
						"comic_id": "bianfuxia-dccomics",
						"name": "蝙蝠侠",
						"author": "DC Comics",
						"type_names": ["科幻", "冒险"],
						"topic_img": "bianfuxia-dccomics.jpg"
					},
					{
						"comic_id": "wudishaoxia-image",
						"name": "无敌少侠",
						"author": "Image",
						"type_names": ["热血", "科幻"],
						"topic_img": "wudishaoxia-image.jpg"
					}
				]
			}`))

		case r.URL.Path == "/search":
			w.Header().Set("Content-Type", "text/html; charset=utf-8")
			_, _ = w.Write([]byte(`<!doctype html><html><body>
				<div class="comics-card">
					<a href="/comic/wudishaoxia-image" title="無敵少俠" class="comics-card__poster">
						<amp-img src="https://static-tw.baozimh.com/cover/wudishaoxia-image.jpg?w=285&amp;h=375&amp;q=100"></amp-img>
					</a>
					<div class="comics-card__title"><h3>無敵少俠</h3></div>
					<small class="tags">Image</small>
				</div>
			</body></html>`))

		case r.URL.Path == "/comic/bianfuxia-dccomics":
			w.Header().Set("Content-Type", "text/html; charset=utf-8")
			_, _ = w.Write([]byte(`<!doctype html><html><head>
				<meta property="og:image" content="https://static-tw.baozimh.com/cover/bianfuxia-dccomics.jpg" />
			</head><body>
				<div class="comics-detail__info">
					<h1 class="comics-detail__title">蝙蝠侠</h1>
					<div class="comics-detail__author">DC Comics</div>
					<div class="supporting-text">
						<div class="tag-list">
							<span class="tag">连载中</span>
							<span class="tag">regions.欧美</span>
							<span class="tag">科幻</span>
						</div>
						<em>(2026年12月24日 更新)</em>
					</div>
					<p class="comics-detail__desc">哥谭黑暗骑士中文汉化全集。</p>
				</div>
				<div id="chapter-items">
					<a class="comics-chapters__item" href="/user/page_direct?comic_id=bianfuxia-dccomics&amp;section_slot=0&amp;chapter_slot=0"><span>第1话</span></a>
					<a class="comics-chapters__item" href="/user/page_direct?comic_id=bianfuxia-dccomics&amp;section_slot=0&amp;chapter_slot=1"><span>第2话</span></a>
				</div>
				<div id="chapters_other_list">
					<a class="comics-chapters__item" href="/user/page_direct?comic_id=bianfuxia-dccomics&amp;section_slot=0&amp;chapter_slot=2"><span>第3话</span></a>
				</div>
				<div class="recommend">
					<div class="comics-card">
						<a href="/comic/chaoren-dccomics" title="超人"><h3>超人</h3></a>
						<amp-img src="https://static-tw.baozimh.com/cover/chaoren-dccomics.jpg"></amp-img>
					</div>
				</div>
			</body></html>`))

		case r.URL.Path == "/user/page_direct":
			w.Header().Set("Content-Type", "text/html; charset=utf-8")
			_, _ = w.Write([]byte(`<!doctype html><html><body>
				<div class="comic-contain">
					<amp-img class="comic-contain__item" src="https://s1.bzcdn.net/scomic/bianfuxia-dccomics/0/0-abc/1.jpg" data-src="https://s1.bzcdn.net/scomic/bianfuxia-dccomics/0/0-abc/1.jpg"></amp-img>
					<amp-img class="comic-contain__item" src="https://s1.bzcdn.net/scomic/bianfuxia-dccomics/0/0-abc/2.jpg" data-src="https://s1.bzcdn.net/scomic/bianfuxia-dccomics/0/0-abc/2.jpg"></amp-img>
				</div>
				<div class="next_chapter"><a id="next-chapter" href="` + srvURL + `/comic/chapter/bianfuxia-dccomics/0_0_2.html">下一頁</a></div>
			</body></html>`))

		case r.URL.Path == "/comic/chapter/bianfuxia-dccomics/0_0_2.html":
			w.Header().Set("Content-Type", "text/html; charset=utf-8")
			_, _ = w.Write([]byte(`<!doctype html><html><body>
				<div class="comic-contain">
					<amp-img class="comic-contain__item" src="https://s1.bzcdn.net/scomic/bianfuxia-dccomics/0/0-abc/3.jpg" data-src="https://s1.bzcdn.net/scomic/bianfuxia-dccomics/0/0-abc/3.jpg"></amp-img>
				</div>
				<div class="next_chapter"><a id="next-chapter" href="` + srvURL + `/comic/chapter/bianfuxia-dccomics/0_1.html">下一話</a></div>
			</body></html>`))

		default:
			http.NotFound(w, r)
		}
	}))
	srvURL = srv.URL
	t.Cleanup(srv.Close)

	src, err := NewVeneraSource(string(rawScript), "https://example.com/meiman.js", "", t.TempDir(), "", true, true)
	if err != nil {
		t.Fatalf("NewVeneraSource(meiman.js): %v", err)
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
	if meta.Key != "meiman_baozi" || !meta.HasExplore || !meta.HasCategory || !meta.HasSearch {
		t.Fatalf("unexpected meiman meta: %+v", meta)
	}

	// Explore tab 0 (singlePageWithMultiPart shelves)
	exp0, err := src.Explore(ctx, 0, 1, "")
	if err != nil {
		t.Fatalf("Explore(0): %v", err)
	}
	if len(exp0.Shelves) < 1 || len(exp0.Shelves[0].Items) != 2 {
		t.Fatalf("unexpected Explore(0) shelves: %+v", exp0)
	}

	// Explore tab 1 (multiPageComicList)
	exp1, err := src.Explore(ctx, 1, 1, "")
	if err != nil {
		t.Fatalf("Explore(1): %v", err)
	}
	if len(exp1.Items) != 2 || exp1.Items[0].ID != "bianfuxia-dccomics" || exp1.MaxPage != 2 {
		t.Fatalf("unexpected Explore(1) items: %+v", exp1)
	}

	// Category comics
	catPage, err := src.CategoryComics(ctx, "科幻超英", "kehuan", []string{"serial", "*"}, 1)
	if err != nil {
		t.Fatalf("CategoryComics: %v", err)
	}
	if len(catPage.Items) != 2 {
		t.Fatalf("unexpected CategoryComics result: %+v", catPage)
	}

	// Search
	sp, err := src.Search(ctx, "无敌少侠", nil, 1, "")
	if err != nil {
		t.Fatalf("Search: %v", err)
	}
	if len(sp.Items) != 1 || sp.Items[0].ID != "wudishaoxia-image" {
		t.Fatalf("unexpected Search result: %+v", sp)
	}

	// Detail with #chapter-items + #chapters_other_list
	det, err := src.LoadInfo(ctx, "bianfuxia-dccomics")
	if err != nil {
		t.Fatalf("LoadInfo: %v", err)
	}
	if det.Title != "蝙蝠侠" || len(det.Chapters) != 1 || len(det.Chapters[0].Chapters) != 3 {
		t.Fatalf("unexpected LoadInfo chapters: %+v", det)
	}
	if det.Chapters[0].Chapters[0].ID != "0_0" || det.Chapters[0].Chapters[2].ID != "0_2" {
		t.Fatalf("unexpected chapter IDs: %+v", det.Chapters[0].Chapters)
	}
	if len(det.Recommend) != 1 || det.Recommend[0].ID != "chaoren-dccomics" {
		t.Fatalf("unexpected recommend: %+v", det.Recommend)
	}

	// Multi-subpage LoadEp must collect page 1 (2 imgs) + subpage _2 (1 img) and stop before 0_1.html
	pages, err := src.LoadEp(ctx, "bianfuxia-dccomics", "0_0")
	if err != nil {
		t.Fatalf("LoadEp: %v", err)
	}
	if len(pages) != 3 {
		t.Fatalf("expected 3 total images across 2 sub-pages, got %d (%+v)", len(pages), pages)
	}
}
