package comic

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
)

func TestInkfoldComicSourceRuntimeContract(t *testing.T) {
	t.Parallel()

	scriptPath := filepath.Join("..", "..", "plugins", "comic", "inkfold.js")
	rawScript, err := os.ReadFile(scriptPath)
	if err != nil {
		t.Fatalf("read inkfold.js: %v", err)
	}

	var unlocked atomic.Bool
	var srvURL string
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch {
		case r.URL.Path == "/manga/library":
			w.Header().Set("Content-Type", "application/json; charset=utf-8")
			_, _ = w.Write([]byte(`[
				{"id":"13","name":"One Piece","B":{"cover":"https://mangakatana.com/imgs/cover/04e/01/dc9fd.jpg","nums":["1","2","1208"]},"A":{"nums":["1","2"]}}
			]`))

		case r.URL.Path == "/manga/catalog":
			w.Header().Set("Content-Type", "application/json; charset=utf-8")
			_, _ = w.Write([]byte(`[
				["13","One Piece","cover/04e/01/dc9fd.jpg",["Action","Adventure","Shounen"],"Manga","Ongoing","1202",696349,["海贼王","ワンピース"]],
				["121496","Solo Leveling","cover/12/sl.jpg",["Action","Fantasy","Full Color","Long Strip"],"Manhwa","Completed","200",615530,["我独自升级"]],
				["1871743186770","Karaoke Iko!","/manga/covers/212e9236-c0e3-4e85-ae92-087495820251/cover.jpg.256.jpg",["Comedy","Slice of Life"],"Manga","Completed","8",12000,["去唱卡拉OK吧"],"D","zh-hk"],
				["7590696770112","Hell's Paradise","/manga/covers/cb77e4a6-3921-43b9-9d64-7d78cd3205ce/cover.jpg.256.jpg",["Action","Historical"],"Manga","Completed","127",150000,["地狱乐"],"K","en"]
			]`))

		case r.URL.Path == "/manga/pass/state":
			w.Header().Set("Content-Type", "application/json")
			if unlocked.Load() {
				_, _ = w.Write([]byte(`{"step":3,"expires":1999999999}`))
			} else {
				_, _ = w.Write([]byte(`{"step":1}`))
			}

		case r.URL.Path == "/manga/pass/post":
			w.Header().Set("Content-Type", "application/json")
			_, _ = w.Write([]byte(`{"step":2,"key":"k-test-123"}`))

		case r.URL.Path == "/manga/pass/visit":
			w.Header().Set("Content-Type", "application/json")
			_, _ = w.Write([]byte(`{"step":2,"key":"k-test-123","visited":true,"attempt":"att-1","waitMs":20}`))

		case r.URL.Path == "/manga/pass/return":
			unlocked.Store(true)
			http.SetCookie(w, &http.Cookie{Name: "ink_pass", Value: "ok-24h", Path: "/manga"})
			w.Header().Set("Content-Type", "application/json")
			_, _ = w.Write([]byte(`{"step":3,"expires":1999999999}`))

		case r.URL.Path == "/manga/book/13":
			if !unlocked.Load() {
				http.Error(w, "locked", http.StatusForbidden)
				return
			}
			w.Header().Set("Content-Type", "application/json")
			_, _ = w.Write([]byte(`{
				"B":{"nums":["1","2"],"labels":{"1":"Romance Dawn"},"cover":"https://mangakatana.com/imgs/cover/04e/01/dc9fd.jpg"},
				"A":{"nums":["1","2"]}
			}`))

		case r.URL.Path == "/manga/book/1871743186770":
			// Simulate locked Inkfold gate -> must fall back seamlessly to MangaDex API via cover UUID!
			http.Error(w, "locked", http.StatusForbidden)

		case r.URL.Path == "/manga/pages/13B/1":
			w.Header().Set("Content-Type", "application/json")
			_, _ = w.Write([]byte(`{
				"urls":["https://cdn1.example.com/p1.jpg","https://cdn1.example.com/p2.jpg"],
				"fallback":["https://cdn2.example.com/p1.jpg","https://cdn2.example.com/p2.jpg"],
				"by":"ScanGroup"
			}`))

		case r.URL.Path == "/manga/link/13A/1":
			w.Header().Set("Content-Type", "application/json")
			_ = json.NewEncoder(w).Encode(srvURL + "/ext/mangapill/ch1")

		case r.URL.Path == "/ext/mangapill/ch1":
			w.Header().Set("Content-Type", "text/html; charset=utf-8")
			_, _ = w.Write([]byte(`<!doctype html><html><body>
				<img class="js-page" data-src="https://img.mangapill.example/ch1/001.webp" />
				<img class="js-page" data-src="https://img.mangapill.example/ch1/002.webp" />
			</body></html>`))

		case r.URL.Path == "/md/manga/212e9236-c0e3-4e85-ae92-087495820251/feed":
			w.Header().Set("Content-Type", "application/json")
			_, _ = w.Write([]byte(`{"result":"ok","data":[
				{"id":"ch-zh-001","type":"chapter","attributes":{"chapter":"1","title":"第一话","translatedLanguage":"zh-hk","externalUrl":null,"isUnavailable":false,"pages":2}},
				{"id":"ch-ext-002","type":"chapter","attributes":{"chapter":"2","title":"External","translatedLanguage":"en","externalUrl":"https://mangaplus.example/2","isUnavailable":false,"pages":0}}
			]}`))

		case r.URL.Path == "/md/at-home/server/ch-zh-001":
			w.Header().Set("Content-Type", "application/json")
			_, _ = w.Write([]byte(`{"baseUrl":"https://uploads.mangadex.example","chapter":{"hash":"abc123","data":["01.jpg","02.jpg"],"dataSaver":["01-s.jpg","02-s.jpg"]}}`))

		default:
			http.NotFound(w, r)
		}
	}))
	srvURL = srv.URL
	t.Cleanup(srv.Close)

	src, err := NewVeneraSource(string(rawScript), "https://example.com/inkfold.js", "", t.TempDir(), "", true, true)
	if err != nil {
		t.Fatalf("NewVeneraSource(inkfold.js): %v", err)
	}
	t.Cleanup(func() { _ = src.Close() })

	if err := src.SetSetting("domain", "custom"); err != nil {
		t.Fatalf("SetSetting(domain): %v", err)
	}
	if err := src.SetSetting("customDomain", srv.URL); err != nil {
		t.Fatalf("SetSetting(customDomain): %v", err)
	}
	if err := src.SetSetting("mangadexApi", srv.URL+"/md"); err != nil {
		t.Fatalf("SetSetting(mangadexApi): %v", err)
	}

	ctx := context.Background()

	meta := src.Meta()
	if meta.Key != "mnim_inkfold" || !meta.HasExplore || !meta.HasCategory || !meta.HasSearch || meta.WebLoginURL != "https://mnim.app/manga" {
		t.Fatalf("unexpected inkfold meta: %+v", meta)
	}

	// 1. Explore tab 0 (All popular): streaming tuple scanner parses all 4 titles
	expAll, err := src.Explore(ctx, 0, 1, "")
	if err != nil {
		t.Fatalf("Explore(0): %v", err)
	}
	if len(expAll.Items) != 4 || expAll.Items[0].ID != "13" {
		t.Fatalf("unexpected Explore(0): %+v", expAll)
	}
	if !strings.HasPrefix(expAll.Items[2].Cover, srv.URL+"/manga/covers/") {
		t.Fatalf("expected normalized Inkfold cover URL, got %q", expAll.Items[2].Cover)
	}

	// 2. Explore tab 4 (中文专享): matches zh-hk title
	expZh, err := src.Explore(ctx, 4, 1, "")
	if err != nil {
		t.Fatalf("Explore(4 zh): %v", err)
	}
	if len(expZh.Items) != 1 || expZh.Items[0].ID != "1871743186770" {
		t.Fatalf("unexpected Explore(zh): %+v", expZh)
	}

	// 3. Search by Chinese alias (aka)
	sr, err := src.Search(ctx, "我独自升级", nil, 1, "")
	if err != nil {
		t.Fatalf("Search(alias): %v", err)
	}
	if len(sr.Items) != 1 || sr.Items[0].ID != "121496" {
		t.Fatalf("unexpected Search(alias): %+v", sr)
	}

	// 4. Category filter + sort by chapter count
	catRes, err := src.CategoryComics(ctx, "动作 Action", "tag:Action", []string{"all", "all", "ch"}, 1)
	if err != nil {
		t.Fatalf("CategoryComics: %v", err)
	}
	if len(catRes.Items) != 3 || catRes.Items[0].ID != "13" {
		t.Fatalf("unexpected CategoryComics(Action, sort=ch): %+v", catRes)
	}

	// 5. Locked Inkfold book with MangaDex cover UUID -> seamless unlock-free MangaDex fallback
	detZh, err := src.LoadInfo(ctx, "1871743186770")
	if err != nil {
		t.Fatalf("LoadInfo(zh fallback): %v", err)
	}
	if len(detZh.Chapters) != 1 || len(detZh.Chapters[0].Chapters) != 1 || detZh.Chapters[0].Chapters[0].ID != "md:ch-zh-001" {
		t.Fatalf("expected MangaDex fallback chapter, got %+v", detZh.Chapters)
	}
	mdPages, err := src.LoadEp(ctx, "1871743186770", "md:ch-zh-001")
	if err != nil {
		t.Fatalf("LoadEp(md): %v", err)
	}
	if len(mdPages) != 2 || mdPages[0].ImageKey != "https://uploads.mangadex.example/data/abc123/01.jpg" {
		t.Fatalf("unexpected MangaDex pages: %+v", mdPages)
	}

	// 6. Auto 3-step unlock via postUrl -> native /manga/book/13 dual routes + /manga/pages/ + /manga/link/
	if err := src.SetSetting("postUrl", "https://x.com/Mnilax/status/1234567890123456789"); err != nil {
		t.Fatalf("SetSetting(postUrl): %v", err)
	}
	detNative, err := src.LoadInfo(ctx, "13")
	if err != nil {
		t.Fatalf("LoadInfo(native unlocked): %v", err)
	}
	if len(detNative.Chapters) != 2 || detNative.Chapters[0].Chapters[0].ID != "B:1" || detNative.Chapters[1].Chapters[0].ID != "A:1" {
		t.Fatalf("expected dual Inkfold B+A chapter routes, got %+v", detNative.Chapters)
	}

	pagesB, err := src.LoadEp(ctx, "13", "B:1")
	if err != nil {
		t.Fatalf("LoadEp(B:1): %v", err)
	}
	if len(pagesB) != 2 || pagesB[0].ImageKey != "https://cdn1.example.com/p1.jpg" {
		t.Fatalf("unexpected native B pages: %+v", pagesB)
	}

	pagesA, err := src.LoadEp(ctx, "13", "A:1")
	if err != nil {
		t.Fatalf("LoadEp(A:1 MangaPill scrape): %v", err)
	}
	if len(pagesA) != 2 || pagesA[0].ImageKey != "https://img.mangapill.example/ch1/001.webp" {
		t.Fatalf("unexpected MangaPill scraped pages: %+v", pagesA)
	}
}
