use haru_search::{index, lexical, ranges, snippet};
fn main() {
    let t = std::time::Instant::now();
    let _ = index("서울에서 책을 읽었습니다");
    eprintln!("cold {:?}", t.elapsed());
    let t = std::time::Instant::now();
    for stem in [
        "학교",
        "도서관",
        "서울",
        "한국어",
        "개발자",
        "축구",
        "친구",
        "맛집",
        "데이터베이스",
        "인공지능",
        "자동차",
        "산책",
        "고양이",
        "컴퓨터",
        "책",
        "읽",
        "걷",
        "달리",
        "공부하",
        "먹",
        "아름답",
        "사랑하",
        "가",
        "오",
        "기다리",
    ] {
        for tail in [
            "에서",
            "까지",
            "에게",
            "으로",
            "들과",
            "에",
            "을",
            "가",
            "는",
            "만",
            "다",
            "었다",
            "았어요",
            "습니다",
            "고있다",
            "하였습니다",
            "하고",
            "니까",
            "지만",
            "세요",
        ] {
            let text = format!("🗓 어제 {stem}{tail} 서울 대학교 Apple 하루");
            println!("{}", index(&text));
            for q in [stem, &format!("{stem}다"), "ㅅㅇㄷ", "서울 대학교", "apple"] {
                println!(
                    "{:?} {:?} {:?}",
                    lexical(q),
                    ranges(&text, q),
                    snippet(&text, q)
                );
            }
        }
    }
    eprintln!("warm {:?}", t.elapsed());
}
