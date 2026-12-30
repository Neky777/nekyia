// Pure Canvas Document patch/merge helpers (Alpha 67). No I/O, no panics.
use serde_json::{Map, Value};
use std::collections::{HashMap, HashSet};

const MAX_DEPTH: usize = 64;
const MAX_BRANCHES: usize = 8;

fn within_depth(value: &Value, depth: usize, limit: usize) -> bool {
    if depth > limit {
        return false;
    }
    match value {
        Value::Array(items) => items
            .iter()
            .all(|item| within_depth(item, depth + 1, limit)),
        Value::Object(map) => map
            .values()
            .all(|item| within_depth(item, depth + 1, limit)),
        _ => true,
    }
}

fn non_empty_str<'a>(obj: &'a Map<String, Value>, key: &str) -> Option<&'a str> {
    obj.get(key)
        .and_then(Value::as_str)
        .filter(|s| !s.is_empty())
}

// ---------------------------------------------------------------------------
// patch
// ---------------------------------------------------------------------------

#[derive(Clone, Copy)]
enum Scope<'a> {
    Page(&'a str),
    Component(&'a str),
}

struct Edit<'a> {
    scope: Scope<'a>,
    id: &'a str,
    set: &'a Map<String, Value>,
}

fn parse_edit<'a>(index: usize, change: &'a Value) -> Result<Edit<'a>, String> {
    let prefix = format!("patch[{index}]");
    if !within_depth(change, 0, MAX_DEPTH) {
        return Err(format!("{prefix}: exceeds depth limit"));
    }
    let obj = change
        .as_object()
        .ok_or_else(|| format!("{prefix}: patch item must be an object"))?;
    let scope = match (obj.get("page"), obj.get("component")) {
        (Some(_), Some(_)) => {
            return Err(format!(
                "{prefix}: page and component are mutually exclusive"
            ));
        }
        (Some(value), None) => {
            let page = value
                .as_str()
                .filter(|s| !s.is_empty())
                .ok_or_else(|| format!("{prefix}: page must be a non-empty string"))?;
            Scope::Page(page)
        }
        (None, Some(value)) => {
            let component = value
                .as_str()
                .filter(|s| !s.is_empty())
                .ok_or_else(|| format!("{prefix}: component must be a non-empty string"))?;
            Scope::Component(component)
        }
        (None, None) => {
            return Err(format!("{prefix}: requires page or component"));
        }
    };
    let allowed: &[&str] = match scope {
        Scope::Page(_) => &["page", "id", "set"],
        Scope::Component(_) => &["component", "id", "set"],
    };
    for key in obj.keys() {
        if !allowed.contains(&key.as_str()) {
            return Err(format!("{prefix}: unknown field \"{key}\""));
        }
    }
    let id = non_empty_str(obj, "id")
        .ok_or_else(|| format!("{prefix}: id must be a non-empty string"))?;
    let set_value = obj
        .get("set")
        .ok_or_else(|| format!("{prefix}: missing set"))?;
    let set = set_value
        .as_object()
        .ok_or_else(|| format!("{prefix}: set must be an object"))?;
    if !within_depth(set_value, 0, MAX_DEPTH) {
        return Err(format!("{prefix}: set exceeds depth limit"));
    }
    if set.contains_key("id") || set.contains_key("type") {
        return Err(format!("{prefix}: set cannot change id or type"));
    }
    Ok(Edit { scope, id, set })
}

fn find_node_mut<'a>(node: &'a mut Value, id: &str) -> Result<Option<&'a mut Value>, String> {
    if !node.is_object() {
        return Err("patch: node must be an object".to_string());
    }
    if node.get("id").and_then(Value::as_str) == Some(id) {
        return Ok(Some(node));
    }
    let children = match node.as_object_mut().and_then(|obj| obj.get_mut("children")) {
        None => return Ok(None),
        Some(Value::Array(items)) => items,
        Some(_) => return Err("patch: node children must be an array".to_string()),
    };
    for child in children.iter_mut() {
        if let Some(hit) = find_node_mut(child, id)? {
            return Ok(Some(hit));
        }
    }
    Ok(None)
}

fn apply_set(node: &mut Value, id: &str, set: &Map<String, Value>) -> Result<(), String> {
    let obj = node
        .as_object_mut()
        .ok_or_else(|| format!("node \"{id}\" must be an object"))?;
    let is_frame = obj.get("type").and_then(Value::as_str) == Some("frame");
    for (key, value) in set {
        if key == "id" || key == "type" {
            return Err(format!("cannot change \"{key}\" of node \"{id}\""));
        }
        if key == "children" {
            if !is_frame {
                return Err(format!("cannot set children on non-frame node \"{id}\""));
            }
            if !value.is_array() {
                return Err(format!("children of node \"{id}\" must be an array"));
            }
        }
        obj.insert(key.clone(), value.clone());
    }
    Ok(())
}

pub(super) fn patch(document: &Value, changes: &[Value]) -> Result<Value, String> {
    check_doc(document, "patch")?;
    let mut edits = Vec::with_capacity(changes.len());
    let mut seen: HashSet<(u8, &str, &str)> = HashSet::new();
    for (index, change) in changes.iter().enumerate() {
        let edit = parse_edit(index, change)?;
        let key = match edit.scope {
            Scope::Page(page) => (0u8, page, edit.id),
            Scope::Component(component) => (1u8, component, edit.id),
        };
        if !seen.insert(key) {
            return Err(match edit.scope {
                Scope::Page(_) => format!(
                    "patch[{index}]: duplicate target page \"{}\" node \"{}\"",
                    key.1, key.2
                ),
                Scope::Component(_) => format!(
                    "patch[{index}]: duplicate target component \"{}\" node \"{}\"",
                    key.1, key.2
                ),
            });
        }
        edits.push(edit);
    }
    let mut result = document.clone();
    for edit in &edits {
        let (label, node) = match edit.scope {
            Scope::Page(page_id) => {
                let root = result
                    .as_object_mut()
                    .ok_or_else(|| "patch: document must be an object".to_string())?;
                let pages = root
                    .get_mut("pages")
                    .and_then(Value::as_array_mut)
                    .ok_or_else(|| "patch: document pages must be an array".to_string())?;
                let mut found_page = None;
                for entry in pages.iter_mut() {
                    let page = entry
                        .as_object_mut()
                        .ok_or_else(|| "patch: page entry must be an object".to_string())?;
                    if page.get("id").and_then(Value::as_str) == Some(page_id) {
                        found_page = Some(page);
                        break;
                    }
                }
                let page =
                    found_page.ok_or_else(|| format!("patch: unknown page \"{page_id}\""))?;
                let root_node = page
                    .get_mut("root")
                    .ok_or_else(|| format!("patch: page \"{page_id}\" has no root"))?;
                let node = find_node_mut(root_node, edit.id)?.ok_or_else(|| {
                    format!("patch: unknown node \"{}\" on page \"{page_id}\"", edit.id)
                })?;
                (format!("page \"{page_id}\" node \"{}\"", edit.id), node)
            }
            Scope::Component(component_key) => {
                let root = result
                    .as_object_mut()
                    .ok_or_else(|| "patch: document must be an object".to_string())?;
                let components_value = root
                    .get_mut("components")
                    .ok_or_else(|| format!("patch: unknown component \"{component_key}\""))?;
                let components = components_value
                    .as_object_mut()
                    .ok_or_else(|| "patch: document components must be an object".to_string())?;
                let root_node = components
                    .get_mut(component_key)
                    .ok_or_else(|| format!("patch: unknown component \"{component_key}\""))?;
                let node = find_node_mut(root_node, edit.id)?.ok_or_else(|| {
                    format!(
                        "patch: unknown node \"{}\" in component \"{component_key}\"",
                        edit.id
                    )
                })?;
                (
                    format!("component \"{component_key}\" node \"{}\"", edit.id),
                    node,
                )
            }
        };
        apply_set(node, edit.id, edit.set).map_err(|err| format!("patch {label}: {err}"))?;
    }
    if !within_depth(&result, 0, MAX_DEPTH) {
        return Err("patch: result exceeds depth limit".to_string());
    }
    Ok(result)
}

// ---------------------------------------------------------------------------
// merge
// ---------------------------------------------------------------------------

#[derive(Clone, Copy, PartialEq, Eq)]
enum Mode {
    Generic,
    Doc,
    Page,
    Node,
    ComponentMap,
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum ItemMode {
    Page,
    Node,
}

fn check_doc(value: &Value, label: &str) -> Result<(), String> {
    if !within_depth(value, 0, MAX_DEPTH) {
        return Err(format!("{label}: exceeds depth limit"));
    }
    let obj = value
        .as_object()
        .ok_or_else(|| format!("{label}: document must be an object"))?;
    if obj.get("v").and_then(Value::as_u64) != Some(1) {
        return Err(format!("{label}: document v must be 1"));
    }
    let pages = obj
        .get("pages")
        .and_then(Value::as_array)
        .ok_or_else(|| format!("{label}: document pages must be an array"))?;
    for entry in pages {
        let page = entry
            .as_object()
            .ok_or_else(|| format!("{label}: page entry must be an object"))?;
        let id =
            non_empty_str(page, "id").ok_or_else(|| format!("{label}: page entry missing id"))?;
        if !page.get("root").is_some_and(Value::is_object) {
            return Err(format!("{label}: page \"{id}\" root must be an object"));
        }
    }
    if let Some(components) = obj.get("components") {
        let map = components
            .as_object()
            .ok_or_else(|| format!("{label}: components must be an object"))?;
        for (key, node) in map {
            if !node.is_object() {
                return Err(format!("{label}: component \"{key}\" must be an object"));
            }
        }
    }
    Ok(())
}

fn object_child_mode(mode: Mode, key: &str) -> Option<Mode> {
    match mode {
        Mode::ComponentMap => None,
        Mode::Doc if key == "components" => Some(Mode::ComponentMap),
        _ => Some(Mode::Generic),
    }
}

fn object_path(mode: Mode, key: &str, path: &str) -> String {
    match mode {
        Mode::Doc if key == "components" => "components".to_string(),
        Mode::ComponentMap => format!("{path}[{key}]"),
        _ => format!("{path}.{key}"),
    }
}

pub(super) fn merge(base: &Value, branches: &[Value]) -> Result<Value, String> {
    if !(2..=MAX_BRANCHES).contains(&branches.len()) {
        return Err(format!(
            "merge: requires 2..={MAX_BRANCHES} branch documents, got {}",
            branches.len()
        ));
    }
    check_doc(base, "merge base")?;
    for (index, branch) in branches.iter().enumerate() {
        check_doc(branch, &format!("merge branch {}", index + 1))?;
    }
    if branches.iter().all(|branch| branch == base) {
        return Ok(base.clone());
    }
    let base_obj = base
        .as_object()
        .ok_or_else(|| "merge base: document must be an object".to_string())?;
    let mut branch_objs = Vec::with_capacity(branches.len());
    for branch in branches {
        let obj = branch
            .as_object()
            .ok_or_else(|| "merge branch: document must be an object".to_string())?;
        branch_objs.push(obj);
    }
    merge_object(base_obj, &branch_objs, "document", Mode::Doc)
}

fn merge_object(
    base: &Map<String, Value>,
    branches: &[&Map<String, Value>],
    path: &str,
    mode: Mode,
) -> Result<Value, String> {
    let mut keys: Vec<&str> = Vec::new();
    let mut seen: HashSet<&str> = HashSet::new();
    for key in base.keys() {
        if seen.insert(key.as_str()) {
            keys.push(key.as_str());
        }
    }
    for branch in branches {
        for key in branch.keys() {
            if seen.insert(key.as_str()) {
                keys.push(key.as_str());
            }
        }
    }
    let mut out = Map::new();
    for key in keys {
        let field_path = if mode == Mode::ComponentMap {
            format!("{path}[{key}]")
        } else {
            format!("{path}.{key}")
        };
        if mode == Mode::Doc && key == "pages" {
            let base_pages = base
                .get("pages")
                .and_then(Value::as_array)
                .ok_or_else(|| "pages: base pages must be an array".to_string())?;
            let mut branch_pages: Vec<&[Value]> = Vec::with_capacity(branches.len());
            for (index, branch) in branches.iter().enumerate() {
                let pages = branch
                    .get("pages")
                    .and_then(Value::as_array)
                    .ok_or_else(|| format!("pages: branch {} pages must be an array", index + 1))?;
                branch_pages.push(pages.as_slice());
            }
            let merged = merge_id_list(base_pages, &branch_pages, "pages", ItemMode::Page)?;
            out.insert(key.to_string(), Value::Array(merged));
            continue;
        }
        if mode == Mode::Page && key == "root" {
            let base_root = base
                .get("root")
                .ok_or_else(|| format!("{path}.root: missing root"))?;
            let mut branch_roots: Vec<&Value> = Vec::with_capacity(branches.len());
            for (index, branch) in branches.iter().enumerate() {
                let root = branch
                    .get("root")
                    .ok_or_else(|| format!("{path}.root: branch {} missing root", index + 1))?;
                branch_roots.push(root);
            }
            let merged = merge_node(base_root, &branch_roots, &format!("{path}.root"))?;
            out.insert(key.to_string(), merged);
            continue;
        }
        if mode == Mode::Node && key == "children" {
            let empty: Vec<Value> = Vec::new();
            let base_children: &[Value] = match base.get("children") {
                None => empty.as_slice(),
                Some(Value::Array(items)) => items.as_slice(),
                Some(_) => return Err(format!("{path}.children: children must be an array")),
            };
            let mut branch_children: Vec<&[Value]> = Vec::with_capacity(branches.len());
            for (index, branch) in branches.iter().enumerate() {
                let items: &[Value] = match branch.get("children") {
                    None => empty.as_slice(),
                    Some(Value::Array(items)) => items.as_slice(),
                    Some(_) => {
                        return Err(format!(
                            "{path}.children: branch {} children must be an array",
                            index + 1
                        ));
                    }
                };
                branch_children.push(items);
            }
            let merged = merge_id_list(
                base_children,
                &branch_children,
                &format!("{path}.children"),
                ItemMode::Node,
            )?;
            // If every branch omitted the field, preserve the field deletion.
            if branches
                .iter()
                .any(|branch| branch.contains_key("children"))
            {
                out.insert(key.to_string(), Value::Array(merged));
            }
            continue;
        }

        let base_value = base.get(key);
        let values: Vec<Option<&Value>> = branches.iter().map(|branch| branch.get(key)).collect();
        let changed: Vec<usize> = (0..values.len())
            .filter(|&index| values[index] != base_value)
            .collect();
        if changed.is_empty() {
            if let Some(value) = base_value {
                out.insert(key.to_string(), value.clone());
            }
            continue;
        }
        if changed.iter().any(|&index| values[index].is_none()) {
            if changed.iter().any(|&index| values[index].is_some()) {
                return Err(format!("{field_path}: change-vs-delete conflict"));
            }
            continue;
        }
        // Every changed branch has a value here.
        let Some(base_value) = base_value else {
            let all_objects_or_absent = values
                .iter()
                .all(|value| value.is_none_or(Value::is_object));
            if all_objects_or_absent && let Some(child_mode) = object_child_mode(mode, key) {
                let empty = Map::new();
                let mut branch_objs: Vec<&Map<String, Value>> = Vec::with_capacity(values.len());
                for value in &values {
                    match value {
                        Some(item) => branch_objs.push(
                            item.as_object()
                                .ok_or_else(|| format!("{field_path}: expected object"))?,
                        ),
                        None => branch_objs.push(&empty),
                    }
                }
                let child_path = object_path(mode, key, path);
                let merged = merge_object(&empty, &branch_objs, &child_path, child_mode)?;
                out.insert(key.to_string(), merged);
                continue;
            }
            let first =
                values[changed[0]].ok_or_else(|| format!("{field_path}: missing addition"))?;
            for &index in &changed {
                match values[index] {
                    Some(value) if value == first => {}
                    _ => return Err(format!("{field_path}: conflicting concurrent addition")),
                }
            }
            out.insert(key.to_string(), first.clone());
            continue;
        };

        let mut first_changed: Option<&Value> = None;
        let mut all_equal = true;
        for &index in &changed {
            let Some(value) = values[index] else {
                return Err(format!("{field_path}: change-vs-delete conflict"));
            };
            match first_changed {
                None => first_changed = Some(value),
                Some(first) => {
                    if first != value {
                        all_equal = false;
                    }
                }
            }
        }
        let first = first_changed.ok_or_else(|| format!("{field_path}: missing change"))?;
        if all_equal {
            out.insert(key.to_string(), first.clone());
            continue;
        }
        if mode == Mode::ComponentMap {
            if base_value.is_object()
                && values
                    .iter()
                    .all(|value| matches!(value, Some(item) if item.is_object()))
            {
                let mut branch_values: Vec<&Value> = Vec::with_capacity(values.len());
                for value in &values {
                    let item =
                        value.ok_or_else(|| format!("{field_path}: change-vs-delete conflict"))?;
                    branch_values.push(item);
                }
                let merged = merge_node(base_value, &branch_values, &format!("{path}[{key}]"))?;
                out.insert(key.to_string(), merged);
                continue;
            }
            return Err(format!("{field_path}: conflicting property \"{key}\""));
        }
        if let Some(child_mode) = object_child_mode(mode, key)
            && base_value.is_object()
            && values
                .iter()
                .all(|value| matches!(value, Some(item) if item.is_object()))
        {
            let base_obj = base_value
                .as_object()
                .ok_or_else(|| format!("{field_path}: expected object"))?;
            let mut branch_objs: Vec<&Map<String, Value>> = Vec::with_capacity(values.len());
            for value in &values {
                let item =
                    value.ok_or_else(|| format!("{field_path}: change-vs-delete conflict"))?;
                branch_objs.push(
                    item.as_object()
                        .ok_or_else(|| format!("{field_path}: expected object"))?,
                );
            }
            let child_path = object_path(mode, key, path);
            let merged = merge_object(base_obj, &branch_objs, &child_path, child_mode)?;
            out.insert(key.to_string(), merged);
            continue;
        }
        return Err(format!("{field_path}: conflicting property \"{key}\""));
    }
    Ok(Value::Object(out))
}

fn merge_page(base: &Value, branches: &[&Value], path: &str) -> Result<Value, String> {
    let base_obj = base
        .as_object()
        .ok_or_else(|| format!("{path}: page must be an object"))?;
    let mut branch_objs = Vec::with_capacity(branches.len());
    for (index, branch) in branches.iter().enumerate() {
        let obj = branch
            .as_object()
            .ok_or_else(|| format!("{path}: branch {} page must be an object", index + 1))?;
        branch_objs.push(obj);
    }
    merge_object(base_obj, &branch_objs, path, Mode::Page)
}

fn merge_node(base: &Value, branches: &[&Value], prefix: &str) -> Result<Value, String> {
    let base_obj = base
        .as_object()
        .ok_or_else(|| format!("{prefix}: node must be an object"))?;
    let base_id =
        non_empty_str(base_obj, "id").ok_or_else(|| format!("{prefix}: node missing id"))?;
    let path = format!("{prefix}[{base_id}]");
    let base_type = base_obj
        .get("type")
        .filter(|value| value.is_string())
        .ok_or_else(|| format!("{path}: node missing type"))?;
    let mut branch_objs = Vec::with_capacity(branches.len());
    for (index, branch) in branches.iter().enumerate() {
        let obj = branch
            .as_object()
            .ok_or_else(|| format!("{path}: branch {} node must be an object", index + 1))?;
        match obj.get("id") {
            Some(Value::String(id)) if id == base_id => {}
            _ => {
                return Err(format!(
                    "{path}: branch {} cannot change node id",
                    index + 1
                ));
            }
        }
        if obj.get("type") != Some(base_type) {
            return Err(format!(
                "{path}: branch {} cannot change node type",
                index + 1
            ));
        }
        branch_objs.push(obj);
    }
    merge_object(base_obj, &branch_objs, &path, Mode::Node)
}

fn list_ids<'a>(items: &'a [Value], list_path: &str) -> Result<Vec<&'a str>, String> {
    let mut ids = Vec::with_capacity(items.len());
    let mut seen: HashSet<&str> = HashSet::new();
    for item in items {
        let obj = item
            .as_object()
            .ok_or_else(|| format!("{list_path}: list item must be an object"))?;
        let id =
            non_empty_str(obj, "id").ok_or_else(|| format!("{list_path}: list item missing id"))?;
        if !seen.insert(id) {
            return Err(format!("{list_path}[{id}]: duplicate id"));
        }
        ids.push(id);
    }
    Ok(ids)
}

fn merge_id_list(
    base: &[Value],
    branches: &[&[Value]],
    list_path: &str,
    item_mode: ItemMode,
) -> Result<Vec<Value>, String> {
    let base_ids = list_ids(base, list_path)?;
    let mut branch_ids: Vec<Vec<&str>> = Vec::with_capacity(branches.len());
    for (index, items) in branches.iter().enumerate() {
        let ids =
            list_ids(items, list_path).map_err(|err| format!("branch {}: {err}", index + 1))?;
        branch_ids.push(ids);
    }
    let mut base_map: HashMap<&str, &Value> = HashMap::new();
    for (item, id) in base.iter().zip(base_ids.iter()) {
        base_map.insert(*id, item);
    }
    let mut branch_maps: Vec<HashMap<&str, &Value>> = Vec::with_capacity(branches.len());
    for (items, ids) in branches.iter().zip(branch_ids.iter()) {
        let mut map = HashMap::new();
        for (item, id) in items.iter().zip(ids.iter()) {
            map.insert(*id, item);
        }
        branch_maps.push(map);
    }

    let mut surviving: Vec<&str> = Vec::new();
    let mut surviving_set: HashSet<&str> = HashSet::new();
    for &id in &base_ids {
        let base_item = base_map
            .get(id)
            .copied()
            .ok_or_else(|| format!("{list_path}[{id}]: missing base item"))?;
        let any_deleted = branch_maps.iter().any(|map| !map.contains_key(id));
        if any_deleted {
            for map in &branch_maps {
                if let Some(&item) = map.get(id)
                    && item != base_item
                {
                    return Err(format!("{list_path}[{id}]: change-vs-delete conflict"));
                }
            }
        } else {
            surviving.push(id);
            surviving_set.insert(id);
        }
    }
    let base_surviving: Vec<&str> = base_ids
        .iter()
        .copied()
        .filter(|id| surviving_set.contains(*id))
        .collect();

    let mut reorders: Vec<Vec<&str>> = Vec::new();
    for ids in &branch_ids {
        let present_base: Vec<&str> = ids
            .iter()
            .copied()
            .filter(|id| base_map.contains_key(*id))
            .collect();
        let present_set: HashSet<&str> = present_base.iter().copied().collect();
        let expected: Vec<&str> = base_ids
            .iter()
            .copied()
            .filter(|id| present_set.contains(*id))
            .collect();
        if present_base != expected {
            let sequence: Vec<&str> = present_base
                .iter()
                .copied()
                .filter(|id| surviving_set.contains(*id))
                .collect();
            reorders.push(sequence);
        }
    }
    let final_base: Vec<&str> = if let Some(first) = reorders.first() {
        for other in &reorders[1..] {
            if other != first {
                let mut bad: Option<&str> = None;
                for id in first {
                    let left = first.iter().position(|item| item == id);
                    let right = other.iter().position(|item| item == id);
                    if left != right {
                        bad = Some(*id);
                        break;
                    }
                }
                let bad = bad
                    .or_else(|| first.first().copied())
                    .or_else(|| other.first().copied());
                return Err(match bad {
                    Some(id) => format!("{list_path}[{id}]: conflicting concurrent reorder"),
                    None => format!("{list_path}: conflicting concurrent reorder"),
                });
            }
        }
        first.clone()
    } else {
        base_surviving
    };
    let mut positions: HashMap<&str, usize> = HashMap::new();
    for (index, &id) in final_base.iter().enumerate() {
        positions.insert(id, index);
    }
    let final_len = final_base.len();

    struct PendingAdd<'a> {
        id: &'a str,
        value: &'a Value,
        branch: usize,
        gap: usize,
    }
    let mut adds: Vec<PendingAdd> = Vec::new();
    let mut add_index: HashMap<&str, usize> = HashMap::new();
    for (branch_index, ids) in branch_ids.iter().enumerate() {
        let items = branches[branch_index];
        for (position, &id) in ids.iter().enumerate() {
            if base_map.contains_key(id) {
                continue;
            }
            let mut max_before: Option<usize> = None;
            for &previous in &ids[..position] {
                if let Some(&slot) = positions.get(previous) {
                    max_before = Some(max_before.map_or(slot, |current| current.max(slot)));
                }
            }
            let mut min_after: Option<usize> = None;
            for &next in &ids[position + 1..] {
                if let Some(&slot) = positions.get(next) {
                    min_after = Some(min_after.map_or(slot, |current| current.min(slot)));
                }
            }
            if let (Some(before), Some(after)) = (max_before, min_after)
                && before >= after
            {
                return Err(format!(
                    "{list_path}[{id}]: ambiguous addition placement after reorder"
                ));
            }
            let gap = max_before.map_or(0, |slot| slot + 1);
            if gap > final_len {
                return Err(format!("{list_path}[{id}]: invalid addition placement"));
            }
            let value = items
                .get(position)
                .ok_or_else(|| format!("{list_path}[{id}]: missing addition value"))?;
            if let Some(&existing) = add_index.get(id) {
                let prior = &adds[existing];
                if prior.value != value {
                    return Err(format!(
                        "{list_path}[{id}]: conflicting concurrent addition"
                    ));
                }
                if prior.gap != gap {
                    return Err(format!(
                        "{list_path}[{id}]: ambiguous concurrent add position"
                    ));
                }
                continue;
            }
            add_index.insert(id, adds.len());
            adds.push(PendingAdd {
                id,
                value,
                branch: branch_index,
                gap,
            });
        }
    }
    let mut by_gap: Vec<Vec<usize>> = vec![Vec::new(); final_len + 1];
    for (index, add) in adds.iter().enumerate() {
        by_gap[add.gap].push(index);
    }
    for (gap, indices) in by_gap.iter().enumerate() {
        let Some(&first_index) = indices.first() else {
            continue;
        };
        let first_branch = adds[first_index].branch;
        if let Some(&other) = indices
            .iter()
            .find(|&&index| adds[index].branch != first_branch)
        {
            let id = adds[other].id;
            return Err(format!(
                "{list_path}[{id}]: ambiguous concurrent addition at gap {gap}"
            ));
        }
    }

    let mut out = Vec::with_capacity(final_len + adds.len());
    for gap in 0..=final_len {
        for &index in &by_gap[gap] {
            out.push(adds[index].value.clone());
        }
        if gap == final_len {
            break;
        }
        let id = final_base[gap];
        let base_item = base_map
            .get(id)
            .copied()
            .ok_or_else(|| format!("{list_path}[{id}]: missing base item"))?;
        let mut branch_items: Vec<&Value> = Vec::with_capacity(branch_maps.len());
        for map in &branch_maps {
            let item = map
                .get(id)
                .copied()
                .ok_or_else(|| format!("{list_path}[{id}]: missing branch item"))?;
            branch_items.push(item);
        }
        let merged = match item_mode {
            ItemMode::Page => merge_page(base_item, &branch_items, &format!("{list_path}[{id}]"))?,
            ItemMode::Node => merge_node(base_item, &branch_items, list_path)?,
        };
        out.push(merged);
    }
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn doc() -> Value {
        json!({
            "v": 1,
            "pages": [
                {"id": "home", "name": "Home", "root": {
                    "id": "root", "type": "frame", "layout": "column", "children": [
                        {"id": "title", "type": "text", "text": "Hello", "fontSize": 32},
                        {"id": "body", "type": "text", "text": "Body", "fill": "#111111"}
                    ]
                }},
                {"id": "about", "name": "About", "root": {
                    "id": "about-root", "type": "frame", "children": [
                        {"id": "about-text", "type": "text", "text": "About us"}
                    ]
                }}
            ],
            "components": {
                "button": {"id": "btn", "type": "frame", "children": [
                    {"id": "label", "type": "text", "text": "Press"}
                ]}
            },
            "themes": {"light": {"bg": "#ffffff", "fg": "#111111"}},
            "locales": {"en": {"title": "Hello"}, "ru": {"title": "Привет"}},
            "assets": {"photo": {"type": "image", "src": "data:image/png;base64,AAAA"}},
            "widths": [390, 1440],
            "breakpoint": 600
        })
    }

    fn children_of(doc: &Value, page: &str) -> Vec<Value> {
        doc["pages"]
            .as_array()
            .unwrap()
            .iter()
            .find(|p| p["id"] == page)
            .unwrap()["root"]["children"]
            .as_array()
            .unwrap()
            .clone()
    }

    fn set_children(doc: &Value, page: &str, id: &str, children: Value) -> Value {
        patch(
            doc,
            &[json!({"page": page, "id": id, "set": {"children": children}})],
        )
        .unwrap()
    }

    fn ids(list: &[Value]) -> Vec<&str> {
        list.iter()
            .map(|item| item["id"].as_str().unwrap())
            .collect()
    }

    #[test]
    fn patch_merges_fields_and_replaces_frame_children() {
        let base = doc();
        let result = patch(
            &base,
            &[
                json!({"page": "home", "id": "root", "set": {"children": [
                    {"id": "title", "type": "text", "text": "Changed", "fontSize": 40},
                    {"id": "cta", "type": "frame", "children": [
                        {"id": "cta-label", "type": "text", "text": "Go"}
                    ]}
                ]}}),
                json!({"page": "home", "id": "cta-label", "set": {"fill": "#ff0000"}}),
                json!({"component": "button", "id": "label", "set": {"text": "Send"}}),
            ],
        )
        .unwrap();
        let root = &result["pages"][0]["root"];
        assert_eq!(root["layout"], "column");
        assert_eq!(
            ids(root["children"].as_array().unwrap()),
            vec!["title", "cta"]
        );
        assert_eq!(root["children"][0]["text"], "Changed");
        assert_eq!(root["children"][1]["children"][0]["fill"], "#ff0000");
        assert_eq!(
            result["components"]["button"]["children"][0]["text"],
            "Send"
        );
        // Input is not mutated.
        assert_eq!(base["pages"][0]["root"]["children"][0]["text"], "Hello");
        // Targets can span pages and components independently.
        let both = patch(
            &base,
            &[
                json!({"page": "about", "id": "about-text", "set": {"text": "New"}}),
                json!({"component": "button", "id": "btn", "set": {"gap": 8}}),
            ],
        )
        .unwrap();
        assert_eq!(both["pages"][1]["root"]["children"][0]["text"], "New");
        assert_eq!(both["components"]["button"]["gap"], 8);
    }

    #[test]
    fn patch_rejects_unknown_duplicate_and_malformed() {
        let base = doc();
        for (changes, needle) in [
            (
                vec![json!({"page": "nope", "id": "title", "set": {"x": 1}})],
                "unknown page",
            ),
            (
                vec![json!({"page": "home", "id": "nope", "set": {"x": 1}})],
                "nope",
            ),
            (
                vec![json!({"component": "nope", "id": "label", "set": {"x": 1}})],
                "component",
            ),
            (
                vec![json!({"component": "button", "id": "nope", "set": {"x": 1}})],
                "nope",
            ),
            (
                vec![
                    json!({"page": "home", "id": "title", "set": {"text": "a"}}),
                    json!({"page": "home", "id": "title", "set": {"text": "b"}}),
                ],
                "duplicate",
            ),
            (
                vec![json!({"page": "home", "component": "button", "id": "title", "set": {}})],
                "mutually",
            ),
            (
                vec![json!({"id": "title", "set": {}})],
                "requires page or component",
            ),
            (
                vec![json!({"page": "home", "id": "title", "set": {"id": "x"}})],
                "id",
            ),
            (
                vec![json!({"page": "home", "id": "title", "set": {"type": "rect"}})],
                "type",
            ),
            (
                vec![json!({"page": "home", "id": "title", "set": {"children": []}})],
                "non-frame",
            ),
            (
                vec![json!({"page": "home", "id": "root", "set": {"children": {}}})],
                "array",
            ),
            (
                vec![json!({"page": "home", "id": "title", "set": []})],
                "set",
            ),
            (vec![json!({"page": "home", "id": "title"})], "missing set"),
            (
                vec![json!({"page": "home", "id": "title", "set": {}, "extra": 1})],
                "unknown field",
            ),
            (vec![json!({"page": "home", "id": "", "set": {}})], "id"),
            (
                vec![json!({"page": "home", "id": "title", "set": {}, "set2": 1})],
                "unknown field",
            ),
            (vec![json!(["not an object"])], "object"),
            (vec![json!(null)], "object"),
        ] {
            let err = patch(&base, &changes).unwrap_err();
            assert!(err.contains(needle), "{err:?} should contain {needle:?}");
        }
        assert!(patch(&base, &[json!({"page": "home", "id": "title", "set": {}})]).is_ok());
        let mut bad = base.clone();
        bad["v"] = json!(2);
        assert!(patch(&bad, &[]).is_err());
    }

    #[test]
    fn merge_independent_fields_sections_and_components() {
        let base = doc();
        let a = patch(
            &base,
            &[
                json!({"page": "home", "id": "title", "set": {"text": "A", "mobile": {"fontSize": 22}}}),
                json!({"component": "button", "id": "label", "set": {"text": "Go"}}),
            ],
        )
        .unwrap();
        let mut a = a;
        a["pages"][0]["name"] = json!("Start");
        a["themes"]["light"]["bg"] = json!("#eeeeee");
        a["locales"]["fr"] = json!({"title": "Bonjour"});
        a["assets"]["photo"]["src"] = json!("data:image/png;base64,BBBB");
        let mut b = patch(
            &base,
            &[
                json!({"page": "home", "id": "title", "set": {"fontSize": 48}}),
                json!({"component": "button", "id": "btn", "set": {"fill": "#222222"}}),
            ],
        )
        .unwrap();
        b["themes"]["light"]["fg"] = json!("#000000");
        b["locales"]["de"] = json!({"title": "Hallo"});
        b["assets"]["face"] = json!({"type": "font", "family": "Brand", "weight": 400, "src": "data:font/ttf;base64,CCCC"});
        b["breakpoint"] = json!(700);

        let merged = merge(&base, &[a, b]).unwrap();
        let title = &merged["pages"][0]["root"]["children"][0];
        assert_eq!(title["text"], "A");
        assert_eq!(title["fontSize"], 48);
        assert_eq!(title["mobile"]["fontSize"], 22);
        assert_eq!(merged["pages"][0]["name"], "Start");
        assert_eq!(merged["pages"][1], base["pages"][1]);
        assert_eq!(merged["components"]["button"]["children"][0]["text"], "Go");
        assert_eq!(merged["components"]["button"]["fill"], "#222222");
        assert_eq!(merged["themes"]["light"]["bg"], "#eeeeee");
        assert_eq!(merged["themes"]["light"]["fg"], "#000000");
        assert_eq!(merged["locales"]["fr"]["title"], "Bonjour");
        assert_eq!(merged["locales"]["de"]["title"], "Hallo");
        assert_eq!(
            merged["assets"]["photo"]["src"],
            "data:image/png;base64,BBBB"
        );
        assert_eq!(merged["assets"]["face"]["family"], "Brand");
        assert_eq!(merged["breakpoint"], 700);
        assert_eq!(merged["widths"], json!([390, 1440]));
        // Base untouched.
        assert_eq!(base["pages"][0]["root"]["children"][0]["text"], "Hello");
    }

    #[test]
    fn merge_nested_children_adds_edits_and_components() {
        let base = doc();
        let root_children = children_of(&base, "home");
        let badge = json!({"id": "badge", "type": "text", "text": "New"});
        let footer = json!({"id": "footer", "type": "text", "text": "End"});
        // Branch A inserts badge before title and edits title.
        let mut a = set_children(
            &base,
            "home",
            "root",
            json!([badge, root_children[0].clone(), root_children[1].clone()]),
        );
        a = patch(
            &a,
            &[json!({"page": "home", "id": "title", "set": {"fontSize": 44}})],
        )
        .unwrap();
        // Branch B appends footer after body and edits body.
        let mut b = set_children(
            &base,
            "home",
            "root",
            json!([
                root_children[0].clone(),
                {"id": "body", "type": "text", "text": "Body 2", "fill": "#111111"},
                footer
            ]),
        );
        b = patch(
            &b,
            &[json!({"component": "button", "id": "btn", "set": {"padding": [4, 8, 4, 8]}})],
        )
        .unwrap();
        let merged = merge(&base, &[a, b]).unwrap();
        let kids = children_of(&merged, "home");
        assert_eq!(ids(&kids), vec!["badge", "title", "body", "footer"]);
        assert_eq!(kids[1]["fontSize"], 44);
        assert_eq!(kids[2]["text"], "Body 2");
        assert_eq!(
            merged["components"]["button"]["padding"],
            json!([4, 8, 4, 8])
        );

        // Disjoint additions to a frame with absent children merge only at different gaps;
        // on an empty base both land at gap 0 and are rejected as ambiguous.
        let mut empty = doc();
        empty["pages"][0]["root"]
            .as_object_mut()
            .unwrap()
            .remove("children");
        let x = set_children(
            &empty,
            "home",
            "root",
            json!([{"id": "x", "type": "text", "text": "X"}]),
        );
        let y = set_children(
            &empty,
            "home",
            "root",
            json!([{"id": "y", "type": "text", "text": "Y"}]),
        );
        let err = merge(&empty, &[x.clone(), y]).unwrap_err();
        assert!(err.contains('x') || err.contains('y'), "{err}");
        assert!(merge(&empty, &[x.clone(), x]).is_ok());
    }

    #[test]
    fn merge_delete_change_conflicts_and_nested_deletes() {
        let base = doc();
        let kids = children_of(&base, "home");
        let deleted_body = set_children(&base, "home", "root", json!([kids[0].clone()]));
        let edited_title = patch(
            &base,
            &[json!({"page": "home", "id": "title", "set": {"text": "Edited"}})],
        )
        .unwrap();
        let edited_body = patch(
            &base,
            &[json!({"page": "home", "id": "body", "set": {"text": "Changed"}})],
        )
        .unwrap();
        let ok = merge(&base, &[deleted_body.clone(), edited_title]).unwrap();
        assert_eq!(ids(&children_of(&ok, "home")), vec!["title"]);
        assert_eq!(children_of(&ok, "home")[0]["text"], "Edited");
        let err = merge(&base, &[deleted_body.clone(), edited_body]).unwrap_err();
        assert!(
            err.contains("change-vs-delete") && err.contains("body"),
            "{err}"
        );
        // Both deleting the same node is fine.
        let both_deleted = merge(&base, &[deleted_body.clone(), deleted_body]).unwrap();
        assert_eq!(ids(&children_of(&both_deleted, "home")), vec!["title"]);

        // Nested deletion: editing a grandchild conflicts with deleting its parent.
        let mut nested = doc();
        nested["pages"][0]["root"]["children"][0] = json!({
            "id": "panel", "type": "frame", "children": [
                {"id": "panel-text", "type": "text", "text": "Inside"}
            ]
        });
        let mut drop_panel = nested.clone();
        drop_panel["pages"][0]["root"]["children"] = json!([]);
        let edit_inner = patch(
            &nested,
            &[json!({"page": "home", "id": "panel-text", "set": {"text": "New"}})],
        )
        .unwrap();
        let err = merge(&nested, &[drop_panel, edit_inner]).unwrap_err();
        assert!(
            err.contains("change-vs-delete") && err.contains("panel"),
            "{err}"
        );

        // Identical branches reproduce themselves, including an omitted optional children field.
        let mut bare = base.clone();
        bare["pages"][0]["root"]
            .as_object_mut()
            .unwrap()
            .remove("children");
        let merged = merge(&base, &[bare.clone(), bare.clone()]).unwrap();
        assert_eq!(merged, bare);
    }

    #[test]
    fn merge_reorder_with_edits_and_reject_conflicting_reorders() {
        let mut base = doc();
        base["pages"][0]["root"]["children"] = json!([
            {"id": "a", "type": "text", "text": "A"},
            {"id": "b", "type": "text", "text": "B"},
            {"id": "c", "type": "text", "text": "C"}
        ]);
        let kids = children_of(&base, "home");
        let reordered = set_children(
            &base,
            "home",
            "root",
            json!([kids[1].clone(), kids[0].clone(), kids[2].clone()]),
        );
        let edit_b = patch(
            &base,
            &[json!({"page": "home", "id": "b", "set": {"text": "Bee"}})],
        )
        .unwrap();
        let merged = merge(&base, &[reordered.clone(), edit_b]).unwrap();
        let out = children_of(&merged, "home");
        assert_eq!(ids(&out), vec!["b", "a", "c"]);
        assert_eq!(out[0]["text"], "Bee");

        let other_order = set_children(
            &base,
            "home",
            "root",
            json!([kids[0].clone(), kids[2].clone(), kids[1].clone()]),
        );
        let err = merge(&base, &[reordered, other_order]).unwrap_err();
        assert!(
            err.contains("reorder")
                && (err.contains('b') || err.contains('a') || err.contains('c')),
            "{err}"
        );
    }

    #[test]
    fn merge_conflicting_properties_include_layer_id() {
        let base = doc();
        let a = patch(
            &base,
            &[json!({"page": "home", "id": "title", "set": {"text": "A"}})],
        )
        .unwrap();
        let b = patch(
            &base,
            &[json!({"page": "home", "id": "title", "set": {"text": "B"}})],
        )
        .unwrap();
        let err = merge(&base, &[a.clone(), b]).unwrap_err();
        assert!(
            err.contains("title") && err.contains("text") && err.contains("conflict"),
            "{err}"
        );
        // Identical concurrent edits are accepted.
        let same = merge(&base, &[a.clone(), a]).unwrap();
        assert_eq!(same["pages"][0]["root"]["children"][0]["text"], "A");
        // Same property in a component names the affected node id.
        let c1 = patch(
            &base,
            &[json!({"component": "button", "id": "label", "set": {"text": "X"}})],
        )
        .unwrap();
        let c2 = patch(
            &base,
            &[json!({"component": "button", "id": "label", "set": {"text": "Y"}})],
        )
        .unwrap();
        let err = merge(&base, &[c1, c2]).unwrap_err();
        assert!(err.contains("label") && err.contains("text"), "{err}");
        // Theme property conflict carries the property path.
        let mut t1 = base.clone();
        t1["themes"]["light"]["bg"] = json!("#000000");
        let mut t2 = base.clone();
        t2["themes"]["light"]["bg"] = json!("#111111");
        let err = merge(&base, &[t1, t2]).unwrap_err();
        assert!(err.contains("themes") && err.contains("bg"), "{err}");
    }

    #[test]
    fn merge_concurrent_additions_are_ordered_or_rejected() {
        let base = doc();
        let kids = children_of(&base, "home");
        let before = json!({"id": "badge", "type": "text", "text": "B"});
        let after = json!({"id": "footer", "type": "text", "text": "F"});
        let a = set_children(
            &base,
            "home",
            "root",
            json!([before, kids[0].clone(), kids[1].clone()]),
        );
        let b = set_children(
            &base,
            "home",
            "root",
            json!([kids[0].clone(), kids[1].clone(), after]),
        );
        let merged = merge(&base, &[a, b]).unwrap();
        assert_eq!(
            ids(&children_of(&merged, "home")),
            vec!["badge", "title", "body", "footer"]
        );

        let tail1 = json!({"id": "x", "type": "text", "text": "X"});
        let tail2 = json!({"id": "y", "type": "text", "text": "Y"});
        let a = set_children(
            &base,
            "home",
            "root",
            json!([kids[0].clone(), kids[1].clone(), tail1]),
        );
        let b = set_children(
            &base,
            "home",
            "root",
            json!([kids[0].clone(), kids[1].clone(), tail2]),
        );
        let err = merge(&base, &[a, b]).unwrap_err();
        assert!(
            err.contains("ambiguous")
                && err.contains("addition")
                && (err.contains('x') || err.contains('y')),
            "{err}"
        );

        // Same new id with different content conflicts and names the id.
        let a = set_children(
            &base,
            "home",
            "root",
            json!([kids[0].clone(), kids[1].clone(), {"id": "x", "type": "text", "text": "1"}]),
        );
        let b = set_children(
            &base,
            "home",
            "root",
            json!([kids[0].clone(), kids[1].clone(), {"id": "x", "type": "text", "text": "2"}]),
        );
        let err = merge(&base, &[a, b]).unwrap_err();
        assert!(
            err.contains('x') && err.contains("conflicting concurrent addition"),
            "{err}"
        );
    }

    #[test]
    fn merge_pages_by_id_including_add_delete_and_errors() {
        let base = doc();
        let about = base["pages"][1].clone();
        let mut a = patch(
            &base,
            &[json!({"page": "home", "id": "title", "set": {"text": "From A"}})],
        )
        .unwrap();
        a["pages"].as_array_mut().unwrap().push(json!({"id": "pricing", "name": "Pricing", "root": {"id": "p-root", "type": "frame", "children": []}}));
        let mut b = patch(
            &base,
            &[json!({"page": "about", "id": "about-text", "set": {"text": "From B"}})],
        )
        .unwrap();
        b["pages"][1]["name"] = json!("About Us");
        let merged = merge(&base, &[a, b]).unwrap();
        let pages = merged["pages"].as_array().unwrap();
        assert_eq!(ids(pages), vec!["home", "about", "pricing"]);
        assert_eq!(pages[0]["root"]["children"][0]["text"], "From A");
        assert_eq!(pages[1]["root"]["children"][0]["text"], "From B");
        assert_eq!(pages[1]["name"], "About Us");

        // Concurrent page additions at the same position are ambiguous.
        let mut a = base.clone();
        a["pages"]
            .as_array_mut()
            .unwrap()
            .push(json!({"id": "p1", "name": "P1", "root": {"id": "r1", "type": "frame"}}));
        let mut b = base.clone();
        b["pages"]
            .as_array_mut()
            .unwrap()
            .push(json!({"id": "p2", "name": "P2", "root": {"id": "r2", "type": "frame"}}));
        let err = merge(&base, &[a, b]).unwrap_err();
        assert!(
            err.contains("ambiguous") && (err.contains("p1") || err.contains("p2")),
            "{err}"
        );

        // Delete page vs edit inside page is a change-vs-delete on the page id.
        let mut dropped = base.clone();
        dropped["pages"].as_array_mut().unwrap().pop();
        let mut edited = base.clone();
        edited["pages"][1]["root"]["children"][0]["text"] = json!("Edited");
        let err = merge(&base, &[dropped, edited]).unwrap_err();
        assert!(
            err.contains("about") && err.contains("change-vs-delete"),
            "{err}"
        );
        // Delete vs untouched page succeeds.
        let deleted = base.clone();
        let mut dropped = base.clone();
        dropped["pages"].as_array_mut().unwrap().pop();
        // Branch A deletes "about"; branch B leaves it untouched.
        let merged = merge(&base, &[dropped, deleted]).unwrap();
        assert_eq!(ids(merged["pages"].as_array().unwrap()), vec!["home"]);
        // Sanity: about data was intact in base.
        assert_eq!(about["id"], "about");
    }

    #[test]
    fn merge_components_additions_edits_and_deletes() {
        let base = doc();
        let mut a = patch(
            &base,
            &[json!({"component": "button", "id": "label", "set": {"text": "A"}})],
        )
        .unwrap();
        a["components"]["input"] = json!({"id": "inp", "type": "frame", "children": [
            {"id": "inp-text", "type": "text", "text": "Type"}
        ]});
        let mut b = patch(
            &base,
            &[json!({"component": "button", "id": "btn", "set": {"fill": "#123456"}})],
        )
        .unwrap();
        b["components"]["chip"] = json!({"id": "chip", "type": "frame", "children": []});
        let merged = merge(&base, &[a, b]).unwrap();
        let comps = merged["components"].as_object().unwrap();
        assert!(
            comps.contains_key("button")
                && comps.contains_key("input")
                && comps.contains_key("chip")
        );
        assert_eq!(comps["button"]["children"][0]["text"], "A");
        assert_eq!(comps["button"]["fill"], "#123456");
        assert_eq!(comps["input"]["children"][0]["text"], "Type");

        // Editing nested component nodes on both branches merges by id.
        let mut a = base.clone();
        a["components"]["button"]["children"][0]["fontSize"] = json!(20);
        let mut b = base.clone();
        b["components"]["button"]["children"][0]["fill"] = json!("#ff00ff");
        let merged = merge(&base, &[a, b]).unwrap();
        let label = &merged["components"]["button"]["children"][0];
        assert_eq!(label["fontSize"], 20);
        assert_eq!(label["fill"], "#ff00ff");

        // Same new component key with different bodies conflicts.
        let mut a = base.clone();
        a["components"]["badge"] = json!({"id": "b1", "type": "frame"});
        let mut b = base.clone();
        b["components"]["badge"] = json!({"id": "b2", "type": "frame"});
        let err = merge(&base, &[a, b]).unwrap_err();
        assert!(err.contains("badge") && err.contains("addition"), "{err}");

        // Deleting a component while another branch edits it conflicts with the key in the path.
        let mut dropped = base.clone();
        dropped["components"]
            .as_object_mut()
            .unwrap()
            .remove("button");
        let edited = patch(
            &base,
            &[json!({"component": "button", "id": "label", "set": {"text": "X"}})],
        )
        .unwrap();
        let err = merge(&base, &[dropped.clone(), edited]).unwrap_err();
        assert!(
            err.contains("button") && err.contains("change-vs-delete"),
            "{err}"
        );
        let merged = merge(&base, &[dropped.clone(), dropped.clone()]).unwrap();
        assert!(merged["components"].as_object().unwrap().is_empty());
        // Removing the whole optional section on every branch removes it from the result.
        let mut dropped_section = base.clone();
        dropped_section
            .as_object_mut()
            .unwrap()
            .remove("components");
        let merged = merge(&base, &[dropped_section.clone(), dropped_section]).unwrap();
        assert!(!merged.as_object().unwrap().contains_key("components"));
    }

    #[test]
    fn merge_rejects_bad_arity_malformed_depth_and_type_changes() {
        let base = doc();
        let a = patch(
            &base,
            &[json!({"page": "home", "id": "title", "set": {"text": "A"}})],
        )
        .unwrap();
        assert!(merge(&base, &[]).is_err());
        assert!(merge(&base, std::slice::from_ref(&a)).is_err());
        let nine: Vec<Value> = (0..9).map(|_| base.clone()).collect();
        assert!(merge(&base, &nine).is_err());
        assert!(merge(&json!([]), &[base.clone(), base.clone()]).is_err());
        let mut bad = base.clone();
        bad["v"] = json!(2);
        assert!(merge(&base, &[bad, a.clone()]).is_err());
        let mut bad = base.clone();
        bad["pages"] = json!({});
        assert!(merge(&base, &[bad, a.clone()]).is_err());
        let mut bad = base.clone();
        bad["components"] = json!([]);
        assert!(merge(&base, &[bad, a.clone()]).is_err());
        let mut bad = base.clone();
        bad["components"]["button"] = json!("oops");
        assert!(merge(&base, &[bad, a.clone()]).is_err());
        // Changing node type or root id is rejected rather than silently dropped.
        let mut retyped = base.clone();
        retyped["pages"][0]["root"]["children"][0]["type"] = json!("rect");
        let err = merge(&base, &[retyped, a.clone()]).unwrap_err();
        assert!(err.contains("title") && err.contains("type"), "{err}");
        let mut renumbered = base.clone();
        renumbered["pages"][0]["root"]["id"] = json!("other-root");
        let err = merge(&base, &[renumbered, base.clone()]).unwrap_err();
        assert!(err.contains("root") && err.contains("id"), "{err}");
        // Depth limit.
        let mut deep = json!(0);
        for _ in 0..(MAX_DEPTH + 4) {
            deep = json!([deep]);
        }
        let err = patch(
            &base,
            &[json!({"page": "home", "id": "title", "set": {"text": deep.clone()}})],
        )
        .unwrap_err();
        assert!(err.contains("depth"), "{err}");
        let mut deep_doc = base.clone();
        deep_doc["pages"][0]["root"]["children"][0]["extra"] = deep;
        let err = merge(&base, &[deep_doc, a]).unwrap_err();
        assert!(err.contains("depth"), "{err}");
    }

    #[test]
    fn merge_supports_up_to_eight_branches() {
        let mut base = doc();
        let mut kids = Vec::new();
        for index in 0..8 {
            kids.push(json!({"id": format!("n{index}"), "type": "text", "text": "base"}));
        }
        base["pages"][0]["root"]["children"] = json!(kids);
        let mut branches = Vec::new();
        for index in 0..8 {
            let id = format!("n{index}");
            branches.push(
                patch(
                    &base,
                    &[json!({"page": "home", "id": id, "set": {"text": format!("edit{index}")}})],
                )
                .unwrap(),
            );
        }
        let merged = merge(&base, &branches).unwrap();
        let out = children_of(&merged, "home");
        assert_eq!(out.len(), 8);
        for (index, node) in out.iter().enumerate() {
            assert_eq!(node["text"], format!("edit{index}"));
        }
    }
}
