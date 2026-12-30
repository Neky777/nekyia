//! A structured document is a self-contained, immutable HTML card. Only this
//! typed data is ever passed to the layout/export paths, never authored code.
use super::*;
use std::collections::HashSet;

const START: &str = r#"<!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><body><script type="application/json" id="nekyia-document">"#;
const VIEWER: &str = include_str!("../../../../Resources/ArtDocument.js");
const MAX_NODES: usize = 4096;
const MAX_DEPTH: usize = 24;
const MAX_TARGETS: usize = 32;

fn need(test: bool, message: &str) -> Response<()> {
    if test {
        Ok(())
    } else {
        Err(message.to_owned())
    }
}
fn key(s: &str) -> bool {
    s.len() <= 64
        && s.as_bytes().first().is_some_and(u8::is_ascii_alphabetic)
        && s.bytes()
            .all(|c| c.is_ascii_alphanumeric() || b"_-".contains(&c))
        && !matches!(
            s,
            "constructor" | "prototype" | "toString" | "hasOwnProperty" | "valueOf"
        )
}
fn id(n: &Value) -> Response<&str> {
    n["id"].as_str().filter(|v| key(v)).ok_or_else(|| {
        "Expected a stable ASCII id (letter, then letters, digits, underscore or dash)".into()
    })
}
fn number(v: &Value, min: f64, max: f64) -> bool {
    v.as_f64().is_some_and(|x| (min..=max).contains(&x))
}
fn color(s: &str) -> bool {
    s.len() == 7 && s.starts_with('#') && s[1..].bytes().all(|x| x.is_ascii_hexdigit())
}
fn token(s: &str) -> Option<&str> {
    s.strip_prefix('$').filter(|x| key(x))
}
fn fields<'a>(d: &'a Value, k: &str) -> impl Iterator<Item = (&'a String, &'a Value)> {
    d[k].as_object().into_iter().flatten()
}
fn variant_key(d: &Value, collection: &str, k: &str) -> Response<()> {
    need(
        fields(d, collection).next().is_some()
            && fields(d, collection).all(|(_, values)| values.get(k).is_some()),
        &format!("Missing ${k} in {collection}"),
    )
}

fn check_asset(a: &Value) -> bool {
    let Some(src) = a["src"].as_str() else {
        return false;
    };
    let Some((prefix, data)) = src.split_once(";base64,") else {
        return false;
    };
    if data.is_empty()
        || !data.len().is_multiple_of(4)
        || !data
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b"+/=".contains(&b))
    {
        return false;
    }
    match a["type"].as_str() {
        Some("image") => matches!(
            prefix,
            "data:image/png" | "data:image/jpeg" | "data:image/webp"
        ),
        Some("font") => {
            matches!(prefix, "data:font/ttf" | "data:font/otf")
                && a["family"]
                    .as_str()
                    .is_some_and(|x| !x.trim().is_empty() && x.len() <= 96)
                && a.get("weight").is_none_or(weight)
        }
        _ => false,
    }
}
fn weight(v: &Value) -> bool {
    v.as_u64()
        .is_some_and(|n| (100..=900).contains(&n) && n % 100 == 0)
}
fn valid_style(k: &str, v: &Value) -> bool {
    let s = v.as_str().unwrap_or("");
    match k {
        "x" | "y" => number(v, -100000., 100000.),
        "radius" | "gap" => number(v, 0., 10000.),
        "w" | "h" => matches!(s, "fill" | "hug") || number(v, 0.01, 100000.),
        "hidden" | "clip" | "mask" => v.is_boolean(),
        "toState" => key(s),
        "opacity" => number(v, 0., 1.),
        "align" => matches!(s, "start" | "center" | "end" | "stretch"),
        "justify" => matches!(s, "start" | "center" | "end" | "between"),
        "layout" => matches!(s, "row" | "column" | "free"),
        "padding" => {
            number(v, 0., 10000.)
                || v.as_array()
                    .is_some_and(|a| a.len() == 4 && a.iter().all(|x| number(x, 0., 10000.)))
        }
        "fill" => color(s) || token(s).is_some(),
        "fontSize" => number(v, 1., 1024.),
        "lineHeight" => number(v, 0.1, 8.),
        "weight" => weight(v),
        "fontFamily" | "name" => !s.trim().is_empty() && s.len() <= 128,
        "spacing" => number(v, -512., 512.),
        "textAlign" => matches!(s, "left" | "center" | "right"),
        "text" => v.is_string() && s.len() <= 32768,
        "asset" => key(s),
        "fit" => matches!(s, "cover" | "contain"),
        "d" => {
            !s.trim().is_empty()
                && s.len() <= 65536
                && s.bytes().all(|b| {
                    b.is_ascii_whitespace()
                        || b.is_ascii_digit()
                        || b"MmLlHhVvCcSsQqTtAaZzEe+.,-".contains(&b)
                })
        }
        "viewBox" => {
            let nums: Vec<_> = s
                .split_ascii_whitespace()
                .take(5)
                .map(|x| x.parse::<f64>().unwrap_or(f64::NAN))
                .collect();
            nums.len() == 4 && nums.iter().all(|v| v.is_finite()) && nums[2] > 0. && nums[3] > 0.
        }
        _ => false,
    }
}
fn styles(d: &Value, obj: &Obj, kind: &str, node: &str, patch: bool) -> Response<()> {
    for (k, v) in obj {
        if !patch
            && matches!(
                k.as_str(),
                "id" | "type" | "children" | "component" | "mobile" | "states"
            )
        {
            continue;
        }
        let allowed = match k.as_str() {
            "name" | "w" | "h" | "x" | "y" | "hidden" | "opacity" => true,
            "clip" => !patch && kind == "frame",
            "mask" => !patch && matches!(kind, "rect" | "ellipse" | "path"),
            "toState" => d["states"]
                .as_array()
                .is_some_and(|states| states.contains(v)),
            "text" | "fontSize" | "weight" | "fontFamily" | "lineHeight" | "textAlign"
            | "spacing" => kind == "text",
            "fill" => !matches!(kind, "instance" | "image"),
            "radius" => matches!(kind, "frame" | "rect" | "image"),
            "align" | "justify" | "gap" | "layout" | "padding" => kind == "frame",
            "d" | "viewBox" => kind == "path",
            "asset" | "fit" => kind == "image",
            _ => false,
        };
        need(
            allowed && valid_style(k, v),
            &format!(
                "Invalid property {node}.{}",
                k.chars().take(64).collect::<String>()
            ),
        )?;
        if matches!(k.as_str(), "fill" | "text")
            && let Some(t) = v.as_str().and_then(token)
        {
            variant_key(d, if k == "fill" { "themes" } else { "locales" }, t)?;
        }
        if k == "asset" {
            need(
                d["assets"][v.as_str().unwrap_or("")]["type"] == "image",
                &format!("{node}: image not found"),
            )?;
        }
    }
    Ok(())
}
fn validate_node<'a>(
    d: &Value,
    n: &'a Value,
    seen: &mut HashSet<&'a str>,
    depth: usize,
) -> Response<()> {
    let name = id(n)?;
    need(seen.insert(name), &format!("Duplicate layer {name}"))?;
    need(
        depth <= MAX_DEPTH && seen.len() <= MAX_NODES,
        "Document nesting or layer limit exceeded",
    )?;
    let kind = n["type"].as_str().ok_or("Missing layer type")?;
    let data = n.as_object().ok_or("Expected layer")?;
    styles(d, data, kind, name, false)?;
    if let Some(mobile) = data.get("mobile") {
        styles(
            d,
            mobile.as_object().ok_or("Invalid mobile override")?,
            kind,
            name,
            true,
        )?;
    }
    if let Some(states) = data.get("states") {
        for (state, values) in states.as_object().ok_or("Invalid state overrides")? {
            need(
                d["states"]
                    .as_array()
                    .is_some_and(|xs| xs.iter().any(|x| x == state)),
                "Undeclared state",
            )?;
            styles(
                d,
                values.as_object().ok_or("Invalid state style")?,
                kind,
                name,
                true,
            )?;
        }
    }
    let versions = || {
        std::iter::once(n)
            .chain(n.get("mobile"))
            .chain(fields(n, "states").map(|(_, v)| v))
    };
    if n["mask"] == true {
        need(
            versions().all(|x| {
                x["hidden"] != true
                    && ["w", "h"]
                        .iter()
                        .all(|k| x.get(*k).is_none_or(Value::is_number))
            }),
            "Masks need visible, numeric geometry",
        )?;
    }
    if matches!(kind, "ellipse" | "rect" | "image" | "path") {
        need(
            versions().all(|x| x["w"] != "hug" && x["h"] != "hug"),
            "Shape dimensions cannot hug",
        )?;
    }
    need(
        kind == "frame" || !data.contains_key("children"),
        "Only frames can have children",
    )?;
    need(
        kind == "instance" || !data.contains_key("component"),
        "Only instances can reference components",
    )?;
    match kind {
        "frame" => {
            if let Some(children) = data.get("children") {
                let children = children.as_array().ok_or("Invalid children")?;
                for (i, child) in children.iter().enumerate() {
                    if child["mask"] == true {
                        need(
                            i == 0
                                && children.len() > 1
                                && n["layout"] == "free"
                                && n["w"].is_number()
                                && n["h"].is_number()
                                && versions().all(|v| {
                                    v.get("layout").is_none_or(|l| l == "free")
                                        && ["w", "h"]
                                            .iter()
                                            .all(|k| v.get(*k).is_none_or(Value::is_number))
                                }),
                            "Place a mask first in a fixed-size free frame with content after it",
                        )?;
                    }
                    validate_node(d, child, seen, depth + 1)?;
                }
            }
        }
        "text" => need(n["text"].is_string(), "Text layer requires text")?,
        "instance" => need(
            n["component"]
                .as_str()
                .is_some_and(|k| d["components"].get(k).is_some()),
            "Unknown component",
        )?,
        "path" | "rect" | "ellipse" | "image" => {
            need(
                ["w", "h"]
                    .iter()
                    .all(|k| n[*k].is_number() || n[*k] == "fill"),
                "Shapes require w and h",
            )?;
            if kind == "path" {
                need(n["d"].is_string(), "Missing path data")?
            }
            if kind == "image" {
                need(n["asset"].is_string(), "Missing image asset")?
            }
        }
        _ => return Err("Unknown layer type".into()),
    }
    Ok(())
}
// Cap expansion as well as stored nodes. Nested component references can
// otherwise turn a few bytes of input into an unbounded layout.
fn expand<'a>(
    d: &'a Value,
    n: &'a Value,
    stack: &mut Vec<&'a str>,
    depth: usize,
    left: &mut usize,
) -> Response<()> {
    need(
        depth <= MAX_DEPTH && *left > 0,
        "Too many expanded layers or levels",
    )?;
    *left -= 1;
    if let Some(k) = n["component"].as_str() {
        need(!stack.contains(&k), "Circular component reference")?;
        stack.push(k);
        expand(d, &d["components"][k], stack, depth + 1, left)?;
        stack.pop();
    }
    for child in n["children"].as_array().into_iter().flatten() {
        expand(d, child, stack, depth + 1, left)?;
    }
    Ok(())
}
pub(super) fn validate(d: &Value) -> Response<()> {
    need(d["v"] == 1, "Expected Canvas document v1")?;
    let pages = d["pages"]
        .as_array()
        .filter(|x| (1..=64).contains(&x.len()))
        .ok_or("Expected 1..64 pages")?;
    for (k, limit) in [
        ("themes", 16),
        ("locales", 64),
        ("assets", 256),
        ("components", 256),
    ] {
        if let Some(map) = d.get(k) {
            need(
                map.as_object()
                    .is_some_and(|o| o.len() <= limit && o.keys().all(|k| key(k))),
                &format!("Invalid {k} collection"),
            )?;
        }
    }
    for group in ["themes", "locales"] {
        for (_, values) in fields(d, group) {
            for (k, v) in values.as_object().ok_or("Expected a map of tokens")? {
                need(
                    key(k)
                        && v.as_str().is_some_and(|s| {
                            if group == "themes" {
                                color(s)
                            } else {
                                s.len() <= 32768
                            }
                        }),
                    "Invalid theme colour or translation",
                )?;
            }
        }
    }
    for (k, a) in fields(d, "assets") {
        need(check_asset(a), &format!("Invalid embedded asset {k}"))?;
    }
    if let Some(states) = d.get("states") {
        let mut seen = HashSet::new();
        need(
            states.as_array().is_some_and(|a| {
                (1..=16).contains(&a.len())
                    && a.iter()
                        .all(|s| s.as_str().is_some_and(|k| key(k) && seen.insert(k)))
            }),
            "Use 1..16 distinct state keys",
        )?;
    }
    if let Some(widths) = d.get("widths") {
        let list = widths.as_array().ok_or("Invalid widths")?;
        let mut set = HashSet::new();
        need(
            (1..=12).contains(&list.len())
                && list.iter().all(|n| {
                    n.as_u64()
                        .is_some_and(|w| (320..=2400).contains(&w) && set.insert(w))
                }),
            "Use 1..12 distinct widths in 320..2400",
        )?;
    }
    need(
        d.get("breakpoint")
            .is_none_or(|x| x.as_u64().is_some_and(|n| (320..=2400).contains(&n))),
        "Invalid breakpoint",
    )?;
    let mut remaining = MAX_NODES;
    let mut page_ids = HashSet::new();
    for p in pages {
        need(page_ids.insert(id(p)?), "Duplicate page id")?;
        need(
            p["root"]["type"] == "frame"
                && p["name"]
                    .as_str()
                    .is_some_and(|x| !x.trim().is_empty() && x.len() <= 128),
            "Expected page name and root frame",
        )?;
        validate_node(d, &p["root"], &mut HashSet::new(), 1)?;
    }
    for (_, c) in fields(d, "components") {
        need(c["type"] == "frame", "Component must be a frame")?;
        validate_node(d, c, &mut HashSet::new(), 1)?;
    }
    for n in pages
        .iter()
        .map(|p| &p["root"])
        .chain(fields(d, "components").map(|(_, n)| n))
    {
        expand(d, n, &mut vec![], 1, &mut remaining)?;
    }
    Ok(())
}

fn resolve(d: &Value, saved: &Value, selected: &Value) -> Response<Value> {
    let mut t = json!({});
    need(
        selected.is_null()
            || selected.as_object().is_some_and(|o| {
                o.keys()
                    .all(|k| matches!(k.as_str(), "page" | "width" | "theme" | "locale" | "state"))
            }),
        "Invalid target",
    )?;
    for (k, default) in [
        ("page", Some(&d["pages"][0]["id"])),
        ("width", d.get("widths").and_then(|w| w.get(0))),
        ("state", d.get("states").and_then(|s| s.get(0))),
    ] {
        if let Some(v) = selected.get(k).or_else(|| saved.get(k)).or(default) {
            t[k] = v.clone()
        }
    }
    if t.get("width").is_none() {
        t["width"] = json!(390)
    }
    need(
        t["width"]
            .as_u64()
            .is_some_and(|n| (320..=2400).contains(&n)),
        "Expected design width 320..2400",
    )?;
    need(
        d["pages"]
            .as_array()
            .is_some_and(|ps| ps.iter().any(|p| p["id"] == t["page"])),
        "Unknown page",
    )?;
    if let Some(state) = t.get("state") {
        need(
            d["states"].as_array().is_some_and(|xs| xs.contains(state)),
            "Unknown state",
        )?;
    }
    for (k, group) in [("locale", "locales"), ("theme", "themes")] {
        let first = fields(d, group).next().map(|(k, _)| k.as_str());
        let specified = selected.get(k).or_else(|| saved.get(k));
        if first.is_none() && specified.is_none() {
            continue;
        }
        let v = specified
            .map(Value::as_str)
            .unwrap_or(first)
            .ok_or("Invalid target key")?;
        need(d[group].get(v).is_some(), &format!("Unknown {k}"))?;
        t[k] = json!(v);
    }
    Ok(t)
}
fn as_html(d: &Value, target: &Value) -> String {
    let source = json!({"document":d,"target":target})
        .to_string()
        .replace('<', "\\u003c");
    let viewer = VIEWER
        .replace(
            "__INTER_LATIN__",
            &base64(include_bytes!(
                "../../../../Resources/CanvasFonts/inter-latin-wght-normal.woff2"
            )),
        )
        .replace(
            "__INTER_CYRILLIC__",
            &base64(include_bytes!(
                "../../../../Resources/CanvasFonts/inter-cyrillic-wght-normal.woff2"
            )),
        );
    format!("{START}{source}{END}<script>{viewer}{END}")
}
pub(super) fn decode(card: &Value) -> Response<Option<Value>> {
    let Some(s) = card["content"].as_str().and_then(|s| s.strip_prefix(START)) else {
        return Ok(None);
    };
    let data: Value = serde_json::from_str(s.split_once(END).ok_or("Incomplete document")?.0)
        .map_err(|_| "Invalid document data")?;
    validate(&data["document"])?;
    let target = resolve(&data["document"], &Value::Null, &data["target"])?;
    Ok(Some(json!({"document":data["document"],"target":target})))
}
fn required(card: &Value) -> Response<Value> {
    decode(card)?.ok_or_else(||"Select a Canvas document. HTML, WebGL and flat scenes need structured layers for editable export.".to_owned())
}
pub(super) fn inspect(card: &Value, result: &mut Value) -> Response<()> {
    if let Some(mut data) = decode(card)? {
        if let Some(assets) = data["document"]
            .get_mut("assets")
            .and_then(Value::as_object_mut)
        {
            for a in assets.values_mut() {
                let size = a["src"].as_str().map(str::len).unwrap_or(0);
                a["src"] = json!({"encodedBytes":size});
            }
        }
        result["document"] = data["document"].take();
        result["target"] = data["target"].take();
    }
    Ok(())
}
pub(super) fn retarget(card: &mut Value, t: &Value) -> Response<()> {
    let data = required(card)?;
    let target = resolve(&data["document"], &data["target"], t)?;
    card["width"] = target["width"].clone();
    card["content"] = Value::String(as_html(&data["document"], &target));
    Ok(())
}
fn branches(root: &Root, a: &Obj) -> Response<Vec<Value>> {
    let base = string(a, "id")?;
    let ids = a
        .get("branches")
        .and_then(Value::as_array)
        .filter(|l| (2..=8).contains(&l.len()))
        .ok_or("Provide 2..8 branches")?;
    let mut seen = HashSet::new();
    let mut documents = vec![];
    let mut bytes = 0;
    for id in ids {
        let id = id.as_str().ok_or("Invalid branch id")?;
        need(id != base && seen.insert(id), "Duplicate branch or base")?;
        let card = read_card(root, id)?;
        // Require direct siblings. A nested fork must first be resolved against its parent.
        need(
            card["parent"] == base,
            "Expected direct revisions of the same document",
        )?;
        bytes += card["content"].as_str().map(str::len).unwrap_or(0);
        need(
            bytes <= 24 * 1024 * 1024,
            "Branches are too large to combine in one pass",
        )?;
        documents.push(required(&card)?["document"].take());
    }
    Ok(documents)
}
pub(super) fn publish(root: &Root, action: &str, a: &Obj) -> Response<Value> {
    let (d, saved, title, parent, previous_height) = if action == "document" {
        if a.is_empty() {
            return Ok(json!({"example":example(),"format":GUIDE}));
        }
        (
            a.get("document").ok_or("Missing document")?.clone(),
            Value::Null,
            Value::Null,
            a.get("parent").cloned(),
            None,
        )
    } else {
        let original = read(root, a)?;
        let data = required(&original)?;
        let base = &data["document"];
        let next = if action == "patch" {
            let changes = a
                .get("changes")
                .and_then(Value::as_array)
                .filter(|xs| (1..=128).contains(&xs.len()))
                .ok_or("Provide 1..128 changes")?;
            merge::patch(base, changes)?
        } else {
            merge::merge(base, &branches(root, a)?)?
        };
        (
            next,
            data["target"].clone(),
            original["title"].clone(),
            Some(original["id"].clone()),
            original["height"].as_u64(),
        )
    };
    validate(&d)?;
    let t = resolve(&d, &saved, a.get("target").unwrap_or(&Value::Null))?;
    let default_height = if t["width"].as_u64().unwrap_or(0) < 700 {
        844
    } else {
        960
    };
    let previous_height = previous_height.filter(|_| saved["width"] == t["width"]);
    let height = parse_dim(a.get("height"), previous_height.unwrap_or(default_height))?;
    let mut card = json!({"kind":"html","title":a.get("title").unwrap_or(&title),"content":as_html(&d,&t),"width":t["width"],"height":height});
    if let Some(id) = parent {
        card["parent"] = id
    }
    Ok(publish_obj(
        root,
        card.as_object().ok_or("Invalid document")?,
    )?)
}

const GUIDE: &str = "v:1. pages:[{id,name,root:frame}]. Each page/component has unique ASCII layer ids. components:{key:frame}. Node {id,type,name?,w?,h?,x?,y?,opacity?,hidden?,mobile?,states?:{state:style},toState?}. Frame children, layout row|column|free, padding number or [top,right,bottom,left], align start|center|end|stretch, justify start|center|end|between, gap, clip. w,h: number, fill or hug. First shape of a sized free frame may use mask:true. Text: text, fontFamily, fontSize, weight, lineHeight multiplier, spacing, textAlign. rect,ellipse,image,path require sizes. path: d and optional viewBox string; image: asset,fit cover|contain. instance: component. fill: #rrggbb or $themeKey, text may be $translationKey. assets:{id:{type:image|font,src:base64 data URL PNG/JPEG/WebP/TTF/OTF,family?,weight?}}. widths: [390,1440], breakpoint 600. states: ordered keys. Use target {page,width,theme,locale,state}. For HTML or WebGL keep canvas_publish; for .fig use this structure.";
fn example() -> Value {
    json!({"title":"Two states","document":{"v":1,"widths":[390,1440],"states":["closed","open"],
    "themes":{"dark":{"bg":"#101010","fg":"#ffffff"},"light":{"bg":"#ffffff","fg":"#121212"}},
    "locales":{"en":{"label":"Show details"},"ru":{"label":"Подробнее"}},
    "components":{"button":{"id":"base","type":"frame","layout":"row","padding":[12,20,12,20],"radius":24,"fill":"$fg","children":[{"id":"label","type":"text","text":"$label","fill":"$bg"}]}},
    "pages":[{"id":"home","name":"Home","root":{"id":"page","type":"frame","fill":"$bg","padding":48,"mobile":{"padding":20},"gap":24,"children":[
        {"id":"intro","type":"text","text":"Phase Shift","w":"fill","fontSize":72,"mobile":{"fontSize":42},"fill":"$fg"},
        {"id":"action","type":"instance","component":"button","toState":"open","states":{"open":{"toState":"closed"}}},
        {"id":"details","type":"text","text":"18–19 June","fill":"$fg","hidden":true,"states":{"open":{"hidden":false}}}
    ]}}]}})
}
pub(super) fn tools() -> Vec<Value> {
    let target = json!({"type":"object","properties":{"page":{"type":"string"},"width":{"type":"integer","minimum":320,"maximum":2400},"theme":{"type":"string"},"locale":{"type":"string"},"state":{"type":"string"}},"additionalProperties":false});
    let id = json!({"type":"string"});
    let h = json!({"type":"integer","minimum":160,"maximum":2400});
    let tool = |name: &str, description: &str, properties: Value, required: Vec<&str>| json!({"name":format!("canvas_{name}"),"description":description,"inputSchema":{"type":"object","properties":properties,"required":required,"additionalProperties":false}});
    vec![
        tool(
            "document",
            "Publish a structured editable document for .fig export, or call with {} to read the schema and example. Pass title and document {v:1,pages:[{id,name,root}],components?,states?,themes?,locales?,assets?,widths?}. Optional parent revision. Use canvas_publish for free HTML.",
            json!({"title":id,"document":{"type":"object"},"target":target,"height":h,"parent":id}),
            vec![],
        ),
        tool(
            "patch",
            "Fork a document by stable layer id. changes: [{page:\"home\",id:\"hero\",set:{gap:24}}] or [{component:\"button\",id:\"label\",set:{text:\"Go\"}}]. Share the same base id for independent agent work.",
            json!({"id":id,"changes":{"type":"array","items":{"type":"object"}},"title":id,"target":target,"height":h}),
            vec!["id", "changes"],
        ),
        tool(
            "merge",
            "Combine 2..8 direct revisions of base id. Conflicting edits report the field without publishing. Every source survives.",
            json!({"id":id,"branches":{"type":"array","items":id},"title":id,"target":target,"height":h}),
            vec!["id", "branches"],
        ),
        tool(
            "check",
            "Check up to 6 document targets for clipping and overflow in isolated WebKit. One active target by default.",
            json!({"id":id,"targets":{"type":"array","items":target,"minItems":1,"maxItems":6}}),
            vec!["id"],
        ),
    ]
}

fn targets(data: &Value, a: &Obj, export: bool) -> Response<Vec<Value>> {
    let d = &data["document"];
    let saved = &data["target"];
    let limit = if export { MAX_TARGETS } else { 6 };
    let mut requested = vec![];
    if let Some(list) = a.get("targets") {
        need(!a.contains_key("target"), "Use either target or targets")?;
        let list = list
            .as_array()
            .filter(|list| (1..=limit).contains(&list.len()))
            .ok_or("Invalid number of targets")?;
        for entry in list {
            let t = resolve(d, saved, entry)?;
            need(!requested.contains(&t), "Duplicate target")?;
            requested.push(t);
        }
    } else {
        let t = resolve(d, saved, a.get("target").unwrap_or(&Value::Null))?;
        if export && let Some(states) = d["states"].as_array() {
            for state in states {
                let mut variant = t.clone();
                variant["state"] = state.clone();
                requested.push(variant);
            }
        } else {
            requested.push(t);
        }
    }
    Ok(requested)
}
pub(super) fn check(root: &Root, a: &Obj) -> Response<Value> {
    let mut card = read(root, a)?;
    let data = required(&card)?;
    let mut reports = vec![];
    for t in targets(&data, a, false)? {
        // Rebuild from typed data, never run the source card's own scripts here.
        card["content"] = json!(as_html(&data["document"], &t));
        card["width"] = t["width"].clone();
        let raw = render_output(&json!({"cards":[card]}), true)?;
        let mut report: Value =
            serde_json::from_slice(&raw).map_err(|_| "Could not read WebKit layout report")?;
        need(
            report["issues"].is_array() && report["height"].is_number(),
            "Invalid WebKit layout report",
        )?;
        report["target"] = t;
        reports.push(report);
    }
    Ok(json!({"reports":reports}))
}

fn node_path() -> Response<std::path::PathBuf> {
    // GUI apps don't source the user's shell. Only use fixed installations,
    // never a node_modules/.bin from a project directory or a session PATH.
    if let Some(home) = env::var_os("HOME")
        && Path::new(&home).is_absolute()
        && let Ok(entries) = std::fs::read_dir(Path::new(&home).join(".nvm/versions/node"))
    {
        let latest = entries
            .flatten()
            .filter_map(|entry| {
                let name = entry.file_name();
                let mut parts = name.to_str()?.strip_prefix("v24.")?.split('.');
                let version = (
                    parts.next()?.parse::<u32>().ok()?,
                    parts.next()?.parse::<u32>().ok()?,
                );
                let path = entry.path().join("bin/node");
                (parts.next().is_none() && path.is_file()).then_some((version, path))
            })
            .max();
        if let Some((_, path)) = latest {
            return Ok(path);
        }
    }
    [
        "/opt/homebrew/opt/node@24/bin/node",
        "/usr/local/opt/node@24/bin/node",
        "/opt/homebrew/bin/node",
        "/usr/local/bin/node",
        "/usr/bin/node",
    ]
    .iter()
    .map(std::path::PathBuf::from)
    .find(|p| p.is_file())
    .ok_or_else(|| "Export requires a local Node.js 24 installation".into())
}

pub(super) fn fig(root: &Root, a: &Obj) -> Response<Vec<u8>> {
    let card = read(root, a)?;
    let data = required(&card)?;
    let screens = targets(&data, a, true)?;
    let input =
        json!({"document":data["document"],"targets":screens,"title":card["title"]}).to_string();
    let exe = env::current_exe().map_err(|_| "Unknown exporter location")?;
    let contents = exe
        .parent()
        .and_then(Path::parent)
        .ok_or("Missing app bundle")?;
    let mut directory = contents.join("Resources/CanvasFig");
    if cfg!(debug_assertions) && !directory.is_dir() {
        directory = Path::new(env!("CARGO_MANIFEST_DIR")).join("../tools/canvas-fig");
    }
    need(
        directory.join("export.mjs").is_file(),
        "Use the NEKYIA app's packaged nekyia-canvas for export",
    )?;
    let mut child = Command::new(node_path()?)
        .env_clear()
        .current_dir(directory)
        .args(["--max-old-space-size=768", "export.mjs"])
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .map_err(|_| "Could not launch the local .fig exporter")?;
    let mut writer = child.stdin.take().ok_or("Exporter unavailable")?;
    let reader = child.stdout.take().ok_or("Exporter unavailable")?;
    let errors = child.stderr.take().ok_or("Exporter unavailable")?;
    let write = std::thread::spawn(move || writer.write_all(input.as_bytes()));
    const CAP: u64 = 64 * 1024 * 1024;
    let read = std::thread::spawn(move || {
        let mut bytes = vec![];
        reader.take(CAP + 1).read_to_end(&mut bytes).map(|_| bytes)
    });
    let log = std::thread::spawn(move || {
        let mut message = String::new();
        let _ = errors.take(4096).read_to_string(&mut message);
        message
    });
    let start = std::time::Instant::now();
    let success = loop {
        match child.try_wait() {
            Ok(Some(s)) => break s.success(),
            Ok(None) if start.elapsed().as_secs() < 60 => {
                std::thread::sleep(std::time::Duration::from_millis(20))
            }
            _ => {
                let _ = child.kill();
                let _ = child.wait();
                return Err("Export timed out. Try fewer targets.".into());
            }
        }
    };
    let bytes = read
        .join()
        .ok()
        .and_then(|b| b.ok())
        .ok_or("Could not read .fig")?;
    let error = log.join().unwrap_or_default();
    if !success
        || !matches!(write.join(), Ok(Ok(())))
        || bytes.len() > CAP as usize
        || !bytes.starts_with(b"PK\x03\x04")
    {
        return Err(error
            .lines()
            .find(|line| line.starts_with("Canvas export: "))
            .unwrap_or("Could not export the design. Check Node.js 24 and available fonts.")
            .chars()
            .take(256)
            .collect());
    }
    Ok(bytes)
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn state_frames_and_mask_hierarchy() {
        let mut d = example()["document"].take();
        let art = json!({"type":"frame","id":"art","layout":"free","clip":true,"w":180,"h":180,"children":[
            {"type":"ellipse","id":"mask","mask":true,"opacity":0.7,"w":150,"h":150},
            {"type":"path","id":"vector","d":"M0 0 L150 150 L0 150Z","opacity":0.3,"w":150,"h":150}
        ]});
        d["pages"][0]["root"]["children"]
            .as_array_mut()
            .unwrap()
            .push(art);
        validate(&d).unwrap();
        let t = resolve(&d, &Value::Null, &json!({"width":1440})).unwrap();
        let data = required(&json!({"content":as_html(&d,&t)})).unwrap();
        let result = targets(&data, &Obj::new(), true).unwrap();
        assert_eq!(result.len(), 2);
        assert_eq!(result[0]["state"], "closed");
        assert_eq!(result[1]["state"], "open");
        assert_eq!(result[1]["width"], 1440);
        assert_eq!(data["document"], d);
        d["pages"][0]["root"]["children"][3]["children"][0]["states"] =
            json!({"open":{"hidden":true}});
        assert!(validate(&d).is_err());
        d["pages"][0]["root"]["children"][3]["children"]
            .as_array_mut()
            .unwrap()
            .reverse();
        assert!(validate(&d).is_err());
    }
    #[test]
    fn rejects_unresolvable_components_and_states() {
        let mut d = example()["document"].take();
        d["states"] = json!(["closed", "closed"]);
        assert!(validate(&d).is_err());
        d["states"] = json!(["closed", "open"]);
        d["components"]["button"]["children"][0] =
            json!({"type":"instance","id":"nested","component":"button"});
        assert!(validate(&d).is_err());
    }
}
