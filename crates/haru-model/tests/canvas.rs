use haru_model::canvas::CanvasDocument;
use serde_json::json;

#[test]
fn canonical_order_and_invalid_edits() {
    let mut doc = json!({"version":1, "id":"sheet", "mode":"sketch", "background":"white",
    "extent":[1280,720], "elements":[
        {"id":"b","x":0,"y":0,"width":1,"height":1,"order":0,"content":{"text":{"value":"二"}}},
        {"id":"a","x":0,"y":0,"width":1,"height":1,"order":0,"content":{"ink":{
            "points":[[0,0],[1,1]],"weight":2,"marker":false,"text":"","pigment":"blue","pressure":[0,1]
        }}}
    ]});
    let canonical = CanvasDocument::read(&doc.to_string()).unwrap();
    assert_eq!(canonical.elements[0].id, "a");
    for (path, invalid) in [
        ("/version", json!(2)),
        ("/extent/0", json!(0)),
        ("/elements/0/id", json!("a")),
        ("/elements/0/width", json!(-1)),
        ("/elements/1/content/ink/pressure", json!([0])),
        ("/elements/1/content/ink/pressure/0", json!(1.01)),
        ("/elements/1/content/ink/points/0", json!([1])),
    ] {
        let mut copy = doc.clone();
        *copy.pointer_mut(path).unwrap() = invalid;
        assert!(CanvasDocument::read(&copy.to_string()).is_err(), "{path}");
    }
    doc["elements"][0]["skew"] = json!(1);
    assert!(CanvasDocument::read(&doc.to_string()).is_err());
}
