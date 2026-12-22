// Stone Scape Scraper Add-on (Rhai)
// Scanlation group site: https://stonescape.xyz
//
// A Vue site on its own JSON API (verified 2026-12-22 against the site's
// own requests):
//
//   List:     GET /api/series?page&limit&contentType=manhwa[&sort=title]
//             [&search=q] -> {data:[{seriesId, slug, title, originalTitle,
//             coverUrl, description, author, artist, genres:[str],
//             publicationStatus, contentType}], pagination:{page, totalPages}}
//             limit is capped at 50.
//   Popular:  GET /api/series/popular?period=all&contentType=manhwa&limit
//   Series:   GET /api/series/by-slug/{slug}
//   Chapters: GET /api/series/by-slug/{slug}/chapters -> {chapters:[
//             {chapterId, chapterNumber "46.50", title, locked, accessMode,
//             publishedAt}]} (oldest first, all of them in one call)
//   Pages:    GET /api/chapters/{chapterId}/pages -> {pages:[{pageNumber, url}]}
//
// Image and cover URLs are site-relative (/pub/...). Coin-locked chapters
// are skipped; they show up once they turn free. Novels share the catalogue
// and are dropped (no page images).
//
// IDs: series id = slug; chapter id = "{slug}|{chapterId}".

const SITE_ID = "stonescape";
const SITE_NAME = "Stone Scape";
const BASE_URL = "https://stonescape.xyz";
// (Not a const: the host only exposes string constants inside functions.)
fn per_page() { 50 }

fn get_headers() {
    #{
        "User-Agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36",
        "Accept": "application/json, text/plain, */*",
        "Referer": BASE_URL + "/"
    }
}

fn fetch_json(url) {
    let body = "";
    try { body = http_get_with_headers(url, get_headers()); } catch { body = ""; }
    if body == () || body == "" {
        try { body = http_get_plain(url, get_headers()); } catch { body = ""; }
    }
    if body == () || body == "" { return (); }
    let data = ();
    try { data = json_parse(body); } catch { data = (); }
    data
}

fn get_source_info() {
    #{
        id: SITE_ID,
        name: SITE_NAME,
        base_url: BASE_URL,
        language: "en",
        supported_languages: ["en"],
        requires_authentication: false,
        capability_level: "http_only"
    }
}

fn str_or(v, d) {
    if v == () { return d; }
    let s = `${v}`.trim();
    if s == "" { d } else { s }
}

fn abs_url(u) {
    let s = str_or(u, "");
    if s == "" { return (); }
    if s.starts_with("http") { return s; }
    if s.starts_with("/") { return BASE_URL + s; }
    BASE_URL + "/" + s
}

fn map_status(raw) {
    let s = str_or(raw, "").to_lower();
    if s.contains("ongoing") { return "ongoing"; }
    if s.contains("complete") { return "completed"; }
    if s.contains("hiatus") { return "hiatus"; }
    if s.contains("drop") || s.contains("cancel") { return "cancelled"; }
    ()
}

/// "46.50" -> "46.5", "84.00" -> "84".
fn clean_number(raw) {
    let n = str_or(raw, "0");
    if n.contains(".") {
        while n.ends_with("0") { n = n.sub_string(0, n.len() - 1); }
        if n.ends_with(".") { n = n.sub_string(0, n.len() - 1); }
    }
    if n == "" { "0" } else { n }
}

fn slug_of(id_or_url) {
    let s = `${id_or_url}`.trim();
    let i = s.index_of("/series/");
    if i >= 0 { s = s.sub_string(i + 8); }
    s.split("?")[0].split("/")[0].split("|")[0]
}

/// Series map from a list item or the detail object; () for novels.
fn parse_item(item) {
    if type_of(item) != "map" { return (); }
    if str_or(item["contentType"], "").to_lower() == "novel" { return (); }
    let slug = str_or(item["slug"], "");
    let title = str_or(item["title"], "");
    if slug == "" || title == "" { return (); }

    let alt = [];
    let orig = str_or(item["originalTitle"], "");
    if orig != "" && orig != title { alt.push(orig); }
    let genres = [];
    if type_of(item["genres"]) == "array" {
        for g in item["genres"] {
            let name = if type_of(g) == "map" { str_or(g["name"], "") } else { str_or(g, "") };
            if name != "" && name != "webtoons" && !genres.contains(name) { genres.push(name); }
        }
    }
    let authors = [];
    let a = str_or(item["author"], "");
    if a != "" { authors.push(a); }
    let artists = [];
    let r = str_or(item["artist"], "");
    if r != "" { artists.push(r); }
    let description = str_or(item["description"], "").replace("\r\n", "\n");

    #{
        id: slug,
        title: title,
        url: `${BASE_URL}/series/${slug}`,
        cover_url: abs_url(item["coverUrl"]),
        description: if description == "" { () } else { description },
        alternate_titles: alt,
        authors: authors,
        artists: artists,
        status: map_status(item["publicationStatus"]),
        genres: genres,
        tags: [],
        year: (),
        content_rating: "suggestive",
        extra: #{ source_name: SITE_NAME, series_uuid: item["seriesId"], country: item["countryOfOrigin"] }
    }
}

/// One page of a list endpoint as {series, has_more}.
fn list(url) {
    let data = fetch_json(url);
    if type_of(data) != "map" || type_of(data["data"]) != "array" {
        return #{ series: [], has_more: false };
    }
    let series = [];
    for item in data["data"] {
        let s = parse_item(item);
        if s != () { series.push(s); }
    }
    let more = false;
    let p = data["pagination"];
    if type_of(p) == "map" && p["page"] != () && p["totalPages"] != () {
        more = p["page"] < p["totalPages"];
    }
    #{ series: series, has_more: more }
}

fn page_of(page) { if page < 1 { 1 } else { page } }

fn get_latest_updates(page, auth) {
    list(`${BASE_URL}/api/series?page=${page_of(page)}&limit=${per_page()}&contentType=manhwa`)
}

fn get_popular(page, auth) {
    if page_of(page) > 1 { return []; }
    list(`${BASE_URL}/api/series/popular?period=all&contentType=manhwa&limit=${per_page()}`).series
}

// Full catalog sync: title order is the one stable order.
fn get_catalog(page, auth) {
    list(`${BASE_URL}/api/series?page=${page_of(page)}&limit=${per_page()}&contentType=manhwa&sort=title`)
}

fn search_series(q, page, auth) {
    let r = list(`${BASE_URL}/api/series?search=${url_encode(q.trim())}&page=${page_of(page)}&limit=${per_page()}`);
    #{ series: r.series, has_more: r.has_more, total: () }
}

fn get_series(id_or_url, auth) {
    let slug = slug_of(id_or_url);
    let item = fetch_json(`${BASE_URL}/api/series/by-slug/${url_encode(slug)}`);
    if type_of(item) != "map" || item["slug"] == () { throw `${SITE_NAME}: series '${slug}' not found`; }
    let s = parse_item(item);
    if s == () { throw `${SITE_NAME}: '${slug}' is not a comic`; }
    s
}

fn get_chapters(series_id, auth) {
    let slug = slug_of(series_id);
    let data = fetch_json(`${BASE_URL}/api/series/by-slug/${url_encode(slug)}/chapters`);
    if type_of(data) != "map" || type_of(data["chapters"]) != "array" {
        throw `${SITE_NAME}: no chapter list for '${slug}'`;
    }
    let chapters = [];
    for ch in data["chapters"] {
        if ch["locked"] == true { continue; }
        if ch["status"] != () && str_or(ch["status"], "published") != "published" { continue; }
        let cid = str_or(ch["chapterId"], "");
        if cid == "" { continue; }
        let number = clean_number(ch["chapterNumber"]);
        let title = str_or(ch["title"], "");
        let c = #{
            id: `${slug}|${cid}`,
            series_id: slug,
            number: number,
            title: if title == "" { `Chapter ${number}` } else { `Chapter ${number}: ${title}` },
            language: "en",
            scanlator: SITE_NAME,
            url: `${BASE_URL}/series/${slug}/chapter/${cid}`
        };
        let when = if ch["publishedAt"] != () { ch["publishedAt"] } else { ch["createdAt"] };
        if when != () { c.published_at = when; }
        chapters.push(c);
    }
    chapters
}

fn get_chapter_pages(chapter_id, auth) {
    let id = `${chapter_id}`;
    let cid = if id.contains("|") { id.split("|")[1] } else { id.split("?")[0].split("/").pop() };
    let data = fetch_json(`${BASE_URL}/api/chapters/${url_encode(cid)}/pages`);
    if type_of(data) != "map" || type_of(data["pages"]) != "array" {
        throw `${SITE_NAME}: could not load chapter ${cid}`;
    }
    let pages = [];
    let idx = 0;
    for p in data["pages"] {
        let u = if type_of(p) == "map" { abs_url(p["url"]) } else { abs_url(p) };
        if u == () { continue; }
        pages.push(#{ index: idx, url: u, headers: #{ "Referer": BASE_URL + "/" }, referer: BASE_URL + "/" });
        idx += 1;
    }
    pages
}
