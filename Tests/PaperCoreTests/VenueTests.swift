import Foundation
import Testing
@testable import PaperCore

private func day(_ s: String) -> Date { RadarSources.dayFormatter.date(from: s)! }

@Suite("会议与期刊")
struct VenueTests {
    @Test("备注里写明已接收的会议和期刊", arguments: [
        ("Accepted at CVPR 2024", "CVPR 2024"),
        ("CVPR 2024 (Highlight). Project page: https://example.com", "CVPR 2024 · Highlight"),
        ("Accepted to NeurIPS 2023 (Spotlight)", "NeurIPS 2023 · Spotlight"),
        ("ICLR 2024 Oral", "ICLR 2024 · Oral"),
        ("18 pages, 9 figures; CoRL'23", "CoRL 2023"),
        ("To appear in ICRA 2024", "ICRA 2024"),
        ("Published as a conference paper at ICLR 2021", "ICLR 2021"),
        ("15 pages, 5 figures, published in NIPS 2017", "NeurIPS 2017"),
        ("NeurIPS 2023 Datasets and Benchmarks Track", "NeurIPS 2023 · Datasets & Benchmarks"),
        ("Accepted by IEEE Robotics and Automation Letters (RA-L) 2023", "RA-L 2023"),
        ("Accepted to IEEE Transactions on Robotics", "T-RO"),
        ("Findings of EMNLP 2023", "EMNLP 2023 · Findings"),
        ("ACL 2024 Findings, 12 pages", "ACL 2024 · Findings"),
        ("RSS 2023 camera ready. Code available", "RSS 2023"),
        ("Robotics: Science and Systems (RSS) 2025", "RSS 2025"),
        ("TMLR 2024", "TMLR 2024"),
        ("ICML 2024 Workshop on Foundation Models in the Wild", "ICML Workshop 2024"),
        ("Accepted at the CVPRW 2023", "CVPR Workshop 2023"),
        ("2024 IEEE ICRA best paper award finalist", "ICRA 2024 · Best Paper Finalist"),
        ("SIGGRAPH Asia 2023, Journal Track", "SIGGRAPH Asia 2023"),
        ("Accepted to ACM MM 2024", "ACM MM 2024"),
        ("Submitted to ICML 2023, rejected; accepted at NeurIPS 2023", "NeurIPS 2023"),
        ("Accepted for publication at the 41st International Conference on Machine Learning, 2024", "ICML 2024"),
        ("CVPR 2023 camera-ready version; 8 pages main text", "CVPR 2023"),
        ("AAAI-24", "AAAI 2024"),
        ("ICCV, 2023", "ICCV 2023"),
    ]) func accepted(_ c: (String, String)) {
        #expect(VenueDetector.comment(c.0)?.fullLabel == c.1, "\(c.0)")
    }

    @Test("投稿中、挑战赛、模板、扩展自别的论文都不算发表", arguments: [
        "Submitted to ICML 2024", "Under review at ICLR 2025", "Under review as a conference paper at ICLR 2025", "In submission to RSS 2024",
        "15 pages, 5 figures", "Preprint. Work in progress", "Technical report", "2nd place solution to the CVPR 2023 Ego4D challenge",
        "Winner of the NeurIPS 2023 competition track", "An extension of our CVPR 2022 paper", "Technical Report for CVPR 2024 Autonomous Grand Challenge",
        "This work has been submitted to the IEEE for possible publication", "LaTeX template from ICCV 2023", "ICLR 2025 submission", "Rejected from NeurIPS 2023",
        "arXiv admin note: text overlap with arXiv:2301.00001", "Project page: https://cvpr2024.example.com/page", "A preliminary version appeared as a technical note",
        "We compare with MM and FAST baselines", "Code at github.com/foo/ICRA-2024-code", "", "v2: fixed typos in Fig. 3; added RSS feed example",
        "Prepared for submission to IJCV", "Planned for CoRL 2026",
    ]) func notAccepted(_ c: String) {
        let v = VenueDetector.comment(c)
        #expect(v == nil, "\(c) → \(v?.fullLabel ?? "")")
    }

    @Test("年份和首次提交时间差太远的不认")
    func implausible() {
        #expect(VenueDetector.comment("Accepted at CVPR 2017", published: day("2023-05-01")) == nil)
        #expect(VenueDetector.comment("Accepted at CVPR 2024", published: day("2023-12-01"))?.year == 2024)
    }

    @Test("期刊引用", arguments: [
        ("Proceedings of the IEEE/CVF Conference on Computer Vision and Pattern Recognition (CVPR), 2023, pp. 123-456", "CVPR 2023", "123–456"),
        ("IEEE Robotics and Automation Letters, vol. 8, no. 3, pp. 1515-1522, 2023", "RA-L 2023", "1515–1522"),
        ("Nature 596, 583-589 (2021)", "Nature 2021", nil),
        ("ICML 2022", "ICML 2022", nil),
        ("Transactions on Machine Learning Research (TMLR), 2023", "TMLR 2023", nil),
        ("Neurocomputing 512 (2022) 1-12", "Neurocomputing 2022", nil),
        ("Findings of the Association for Computational Linguistics: EMNLP 2023, pages 100-112", "EMNLP 2023", "100–112"),
        ("Proceedings of Machine Learning Research 229 (CoRL 2023)", "CoRL 2023", nil),
        ("Machine Learning 112, 1-30 (2023)", "Machine Learning 2023", nil),
        ("Journal of Obscure Results, vol. 3, 2019", "Journal of Obscure Results 2019", nil),
    ] as [(String, String, String?)]) func journalRefs(_ c: (String, String, String?)) {
        let v = VenueDetector.journalRef(c.0)
        #expect(v?.label == c.1, "\(c.0)")
        #expect(v?.pages == c.2, "\(c.0)")
    }

    @Test("期刊引用里的卷、期")
    func volume() {
        let v = VenueDetector.journalRef("IEEE Robotics and Automation Letters, vol. 8, no. 3, pp. 1515-1522, 2023")
        #expect(v?.volume == "8" && v?.issue == "3" && v?.kind == .journal)
        #expect(VenueDetector.journalRef("Findings of the Association for Computational Linguistics: EMNLP 2023")?.isFindings == true)
        #expect(VenueDetector.journalRef("Proceedings of the IEEE/CVF Conference on Computer Vision and Pattern Recognition Workshops, 2022")?.kind == .workshop)
    }

    @Test("首页上的会议声明", arguments: [
        ("… Google Brain\n31st Conference on Neural Information Processing Systems (NIPS 2017), Long Beach, CA, USA.", "NeurIPS 2017"),
        ("Published as a conference paper at ICLR 2021\nAN IMAGE IS WORTH 16X16 WORDS", "ICLR 2021"),
        ("38th Conference on Neural Information Processing Systems (NeurIPS 2024) Track on Datasets and Benchmarks.", "NeurIPS 2024 · Datasets & Benchmarks"),
        ("Proceedings of the 41 st International Conference on Machine Learning, Vienna, Austria. PMLR 235, 2024. Copyright 2024 by the author(s).", "ICML 2024"),
        ("8th Conference on Robot Learning (CoRL 2024), Munich, Germany.", "CoRL 2024"),
        ("Published in Transactions on Machine Learning Research (08/2024)", "TMLR 2024"),
        ("IEEE ROBOTICS AND AUTOMATION LETTERS. PREPRINT VERSION. ACCEPTED JUNE, 2023 1", "RA-L 2023"),
        ("ACM Trans. Graph., Vol. 42, No. 4, Article 139. Publication date: August 2023.", "TOG 2023"),
        ("SIGGRAPH '23 Conference Proceedings, August 06–10, 2023, Los Angeles, CA, USA", "SIGGRAPH 2023"),
        ("Published as a conference paper at COLM 2024", "COLM 2024"),
        ("Proceedings of the 62nd Annual Meeting of the Association for Computational Linguistics (Volume 1: Long Papers), pages 1–20 August 11-16, 2024", "ACL 2024"),
        ("Findings of the Association for Computational Linguistics: EMNLP 2023, pages 100–112 December 6-10, 2023", "EMNLP 2023 · Findings"),
    ]) func firstPage(_ c: (String, String)) {
        #expect(VenueDetector.firstPage(c.0)?.fullLabel == c.1, "\(c.0)")
    }

    @Test("首页写着投稿中、模板占位符的不算", arguments: [
        "Under review as a conference paper at ICLR 2025\nABSTRACT", "Preprint. Under review.", "Preliminary work. Under review by the International Conference on Machine Learning (ICML). Do not distribute.",
        "Submitted to 8th Conference on Robot Learning (CoRL 2024). Do not distribute.", "Submitted to 38th Conference on Neural Information Processing Systems (NeurIPS 2024). Do not distribute.",
        "Conference acronym 'XX, June 03–05, 2018, Woodstock, NY", "We evaluate on CVPR 2023 challenge data", "Under review as submission to TMLR",
    ]) func notOnFirstPage(_ c: String) {
        let v = VenueDetector.firstPage(c)
        #expect(v == nil, "\(c) → \(v?.fullLabel ?? "")")
    }

    @Test("CCF 等级：第七版；Workshop 和 Findings 不算")
    func ccf() {
        func rank(_ c: String) -> String? { VenueDetector.comment("Accepted at \(c)")?.ccf }
        #expect(rank("ICLR 2026") == "A")
        #expect(rank("IJCAI 2026") == "B")
        #expect(rank("CVPR 2024") == "A")
        #expect(rank("ICRA 2024") == "B")
        #expect(rank("IROS 2024") == "C")
        #expect(rank("CoRL 2024") == nil)
        #expect(rank("CVPR 2024 Workshop on Robotics") == nil)
        #expect(VenueDetector.comment("Findings of ACL 2024")?.ccf == nil)
        #expect(VenueTable.entry(short: "KDD")?.ccf == "A")
        #expect(VenueTable.entry(short: "SIGKDD")?.short == "KDD")
        #expect(VenueTable.entry(short: "TMM")?.ccf == "A")
        #expect(VenueTable.entry(short: "T-RO")?.ccf == "B")
        // 同名的两个会议：不给全称就不猜
        #expect(VenueTable.entry(short: "FSE") == nil)
        #expect(VenueTable.entry(short: "FSE", name: "Fast Software Encryption")?.ccf == "B")
        // 会议和期刊同名
        #expect(VenueTable.entry(short: "WWW")?.kind == .conference)
    }

    @Test("出版物名称对应到正确的会议，长得像的不混淆", arguments: [
        ("2016 IEEE Conference on Computer Vision and Pattern Recognition (CVPR)", "CVPR"),
        ("IEEE/CVF International Conference on Computer Vision (ICCV)", "ICCV"),
        ("neural information processing systems", "NeurIPS"),
        ("Advances in Neural Information Processing Systems 36", "NeurIPS"),
        ("Conference on Robot Learning", "CoRL"),
        ("Robotics: Science and Systems XIX", "RSS"),
        ("The International Journal of Robotics Research", "IJRR"),
        ("2024 IEEE International Conference on Robotics and Automation (ICRA)", "ICRA"),
        ("2023 IEEE/RSJ International Conference on Intelligent Robots and Systems (IROS)", "IROS"),
        ("Proceedings of the AAAI Conference on Artificial Intelligence", "AAAI"),
        ("Proceedings of the Thirty-Third International Joint Conference on Artificial Intelligence", "IJCAI"),
        ("Proceedings of the 30th ACM SIGKDD Conference on Knowledge Discovery and Data Mining", "KDD"),
        ("Asian Conference on Machine Learning", "ACML"),
        ("ACM Transactions on Graphics", "TOG"),
        ("IEEE Transactions on Pattern Analysis and Machine Intelligence", "TPAMI"),
        ("Proceedings of the 2023 Conference on Empirical Methods in Natural Language Processing", "EMNLP"),
        ("Proceedings of the 32nd ACM International Conference on Multimedia", "ACM MM"),
        ("2023 IEEE/CVF Winter Conference on Applications of Computer Vision (WACV)", "WACV"),
        ("Nature Machine Intelligence", "Nature MI"),
    ]) func containers(_ c: (String, String)) {
        #expect(VenueTable.match(container: c.0)?.short == c.1, "\(c.0)")
    }

    @Test("名字更长的另一个会议不会被认成热门会议", arguments: [
        "International Conference on Machine Learning and Cybernetics", "IEEE Transactions on Robotics and Something Else", "Applied Sciences", "Journal of Physics: Conference Series",
        "International Conference on Computer Vision and Graphics Systems",
    ]) func lookalikes(_ c: String) {
        let e = VenueTable.match(container: c)
        #expect(e == nil || !["ICML", "T-RO", "ICCV"].contains(e!.short), "\(c) → \(e?.short ?? "")")
    }

    // MARK: 合并

    @Test("同一出处互相补全；正会优先于 Workshop；手动填写的不被覆盖")
    func merging() {
        var p = Publication()
        p.merge([Venue(short: "RSS", name: "Robotics: Science and Systems", year: 2023, kind: .conference, source: .comment)])
        p.merge([Venue(short: "RSS", name: "Robotics: Science and Systems", year: 2023, kind: .conference, doi: "10.15607/rss.2023.xix.026", source: .crossref),
                 Venue(short: "IJRR", name: "The International Journal of Robotics Research", year: 2024, kind: .journal, source: .crossref)])
        #expect(p.venue?.label == "RSS 2023" && p.venue?.doi != nil)
        #expect(p.others.map(\.label) == ["IJRR 2024"])

        var w = Publication()
        w.merge([VenueDetector.comment("ICML 2023 Workshop on X")!])
        w.merge([Venue(short: "CoRL", name: "Conference on Robot Learning", year: 2023, kind: .conference, source: .openAlex)])
        #expect(w.venue?.label == "CoRL 2023")

        var m = Publication()
        m.venue = Venue(short: "我的会", name: "我的会", year: 2020, kind: .conference, source: .manual)
        m.manual = true
        m.merge([Venue(short: "CVPR", name: "x", year: 2021, kind: .conference, source: .openAlex)])
        #expect(m.venue?.short == "我的会" && m.others.count == 1)
    }

    @Test("旧的 paper.json 没有发表信息也能读；新字段能存能取")
    func coding() throws {
        var p = Paper(id: "arxiv-1", origin: .arxiv, title: "T")
        #expect(try JSONDecoder.iso.decode(Paper.self, from: JSONEncoder.pretty.encode(p)).publication == nil)
        var pub = Publication()
        pub.merge([VenueDetector.comment("CVPR 2024 (Oral)")!])
        pub.citations = 12
        p.publication = pub
        let back = try JSONDecoder.iso.decode(Paper.self, from: JSONEncoder.pretty.encode(p))
        #expect(back.venue?.fullLabel == "CVPR 2024 · Oral" && back.publication?.citations == 12)
        #expect(PaperSearch.matches(blob: back.searchBlob, query: "cvpr 2024 ccf-a"))
        var f = PaperFilter()
        f.ccf = ["A"]
        #expect(f.matches(back) && !f.matches(Paper(id: "x", origin: .arxiv, title: "x")))
        f = PaperFilter()
        f.publicationState = .no
        #expect(!f.matches(back) && f.summary == ["预印本"])
        #expect(try JSONDecoder().decode(PaperFilter.self, from: Data("{}".utf8)).isEmpty)
    }

    // MARK: 引用格式

    @Test("有正式出处时按会议 / 期刊论文引用")
    func citation() {
        var p = Paper(id: "arxiv-2303.04137", origin: .arxiv, title: "Diffusion Policy: Visuomotor Policy Learning via Action Diffusion")
        p.arxivId = "2303.04137"
        p.authors = ["Cheng Chi", "Siyuan Feng"]
        p.published = day("2023-03-07")
        var pub = Publication()
        pub.merge([Venue(short: "RSS", name: "Robotics: Science and Systems", year: 2023, kind: .conference, doi: "10.15607/rss.2023.xix.026", source: .crossref)])
        p.publication = pub
        #expect(Citation.format(p, style: .gbt7714) == "CHI C, FENG S. Diffusion Policy: Visuomotor Policy Learning via Action Diffusion[C]//Robotics: Science and Systems. 2023. DOI:10.15607/rss.2023.xix.026.")
        #expect(Citation.format(p, style: .apa) == "Chi, C., & Feng, S. (2023). Diffusion Policy: Visuomotor Policy Learning via Action Diffusion. In Robotics: Science and Systems. https://doi.org/10.15607/rss.2023.xix.026")
        #expect(Citation.format(p, style: .gbt7714, accessed: day("2026-12-02"), preprint: true).contains("[EB/OL]"))
        let bib = Citation.bibtex(p, venue: p.venue!)
        #expect(bib.hasPrefix("@inproceedings{chi2023diffusion,") && bib.contains("eprint = {2303.04137}") && bib.contains("booktitle = {Robotics: Science and Systems}"))
        p.publication?.venue = Venue(short: "IJRR", name: "The International Journal of Robotics Research", year: 2025, kind: .journal, volume: "44", issue: "10", pages: "1684–1704", source: .crossref)
        #expect(Citation.format(p, style: .gbt7714) == "CHI C, FENG S. Diffusion Policy: Visuomotor Policy Learning via Action Diffusion[J]. The International Journal of Robotics Research, 2025, 44(10): 1684-1704.")
        #expect(Citation.bibtex(p, venue: p.venue!).contains("pages = {1684--1704}"))
    }

    // MARK: 联网结果的解析（样本取自真实返回，已删减）

    private func query(_ arxiv: String?, _ title: String, _ authors: [String]) -> VenueLookup.Query { .init(id: "x", arxivId: arxiv, doi: nil, title: title, authors: authors) }

    @Test("OpenAlex：认正式版本，忽略仓库和来路不明的 DOI")
    func openAlex() throws {
        let json = #"""
        {"results":[
         {"doi":"https://doi.org/10.48550/arxiv.1706.03762","title":"Attention Is All You Need","publication_year":2017,"cited_by_count":129312,
          "primary_location":{"landing_page_url":"https://proceedings.neurips.cc/paper_files/paper/2017/hash/3f5e-Abstract.html"},"biblio":{"volume":"30","issue":null,"first_page":"5998","last_page":"6008"},
          "locations":[{"landing_page_url":"https://proceedings.neurips.cc/paper_files/paper/2017/hash/3f5e-Abstract.html","version":"publishedVersion","source":{"display_name":"neural information processing systems","type":"conference"}},
                       {"landing_page_url":"http://arxiv.org/abs/1706.03762","version":"submittedVersion","source":{"display_name":"arXiv","type":"repository"}},
                       {"landing_page_url":"https://doi.org/10.65215/r5bs2d54","version":"submittedVersion","source":null}]},
         {"doi":"https://doi.org/10.48550/arxiv.2406.09246","title":"OpenVLA: An Open-Source Vision-Language-Action Model","publication_year":2025,"cited_by_count":5406,
          "primary_location":{"landing_page_url":"https://proceedings.mlr.press/v270/kim25c.html"},"biblio":{},
          "locations":[{"landing_page_url":"https://proceedings.mlr.press/v270/kim25c.html","version":"publishedVersion","source":{"display_name":"Conference on Robot Learning","type":"conference"}},
                       {"landing_page_url":"http://arxiv.org/abs/2406.09246","version":"submittedVersion","source":{"display_name":"arXiv","type":"repository"}}]},
         {"doi":"https://doi.org/10.48550/arxiv.2307.15818","title":"RT-2: Vision-Language-Action Models Transfer Web Knowledge to Robotic Control","publication_year":2023,"cited_by_count":4149,
          "locations":[{"landing_page_url":"http://arxiv.org/abs/2307.15818","version":"submittedVersion","source":{"display_name":"arXiv","type":"repository"}}]}
        ]}
        """#
        let qs = [query("1706.03762", "Attention Is All You Need", []), query("2406.09246", "OpenVLA: An Open-Source Vision-Language-Action Model", []),
                  query("2307.15818", "RT-2: Vision-Language-Action Models Transfer Web Knowledge to Robotic Control", []), query("2303.00001", "Other", [])]
        let r = try #require(VenueLookup.parseOpenAlex(Data(json.utf8), queries: qs))
        #expect(r["1706.03762"]?.venues.map(\.label) == ["NeurIPS 2017"] && r["1706.03762"]?.citations == 129312)
        #expect(r["1706.03762"]?.venues[0].pages == "5998–6008")
        // PMLR 次年才出版：仍是 CoRL 2024
        #expect(r["2406.09246"]?.venues.map(\.label) == ["CoRL 2024"])
        #expect(r["2307.15818"]?.venues.isEmpty == true && r["2307.15818"]?.answered == true)
        #expect(r["2303.00001"] == nil)
        #expect(VenueLookup.parseOpenAlex(Data("<html>".utf8), queries: qs) == nil)
    }

    @Test("Crossref：标题一致、作者对得上才算；相似标题不算")
    func crossref() throws {
        let json = #"""
        {"message":{"items":[
         {"DOI":"10.15607/RSS.2023.XIX.026","title":["Diffusion Policy: Visuomotor Policy Learning via Action Diffusion"],"container-title":["Robotics: Science and Systems XIX"],"type":"proceedings-article",
          "event":{"name":"Robotics: Science and Systems 2023","acronym":"RSS2023","start":{"date-parts":[[2023,7,10]]}},"issued":{"date-parts":[[2023,7,10]]},"author":[{"given":"Cheng","family":"Chi"}],"is-referenced-by-count":735},
         {"DOI":"10.1177/02783649241273668","title":["Diffusion policy: Visuomotor policy learning via action diffusion"],"container-title":["The International Journal of Robotics Research"],"type":"journal-article",
          "issued":{"date-parts":[[2024,10,11]]},"volume":"44","issue":"10-11","page":"1684-1704","author":[{"given":"Cheng","family":"Chi"}],"is-referenced-by-count":898},
         {"DOI":"10.15607/rss.2024.xx.067","title":["3D Diffusion Policy: Generalizable Visuomotor Policy Learning via Simple 3D Representations"],"container-title":["Robotics: Science and Systems XX"],"type":"proceedings-article","issued":{"date-parts":[[2024]]},"author":[{"family":"Ze"}]},
         {"DOI":"10.1109/tmech.2025.1/mm1","title":["Diffusion Policy: Visuomotor Policy Learning via Action Diffusion"],"type":"component","issued":{"date-parts":[[null]]}},
         {"DOI":"10.9/x","title":["Diffusion Policy: Visuomotor Policy Learning via Action Diffusion"],"container-title":["2024 IEEE International Conference on Robotics and Automation (ICRA)"],"type":"proceedings-article","issued":{"date-parts":[[2024]]},"author":[{"family":"Someone"}]}
        ]}}
        """#
        let items = try #require(VenueLookup.parseCrossref(Data(json.utf8)))
        let f = VenueLookup.crossrefVenues(items, query: query("2303.04137", "Diffusion Policy: Visuomotor Policy Learning via Action Diffusion", ["Cheng Chi", "Siyuan Feng"]))
        #expect(f.venues.map(\.label) == ["RSS 2023", "IJRR 2024"])
        #expect(f.venues[0].doi == "10.15607/rss.2023.xix.026" && f.venues[1].volume == "44" && f.venues[1].pages == "1684–1704" && f.citations == 898)
        // ECCV 论文集：丛书名不是出处，年份取论文集名字里的
        let lncs = #"{"message":{"DOI":"10.1007/978-3-031-1","title":["Some Vision Paper Title Here"],"container-title":["Lecture Notes in Computer Science","Computer Vision – ECCV 2022"],"type":"book-chapter","issued":{"date-parts":[[2023]]},"author":[{"family":"Li"}]}}"#
        let one = try #require(VenueLookup.parseCrossref(Data(lncs.utf8)))
        #expect(VenueLookup.crossrefVenues(one, query: query(nil, "Some Vision Paper Title Here", ["Wei Li"])).venues.map(\.label) == ["ECCV 2022"])
    }

    @Test("OpenReview：取接收结果和 Oral / Spotlight，忽略投稿、撤稿和 CoRR")
    func openReview() throws {
        #expect(VenueLookup.openReviewVenue("ICLR 2024 oral", id: "ICLR.cc/2024/Conference")?.fullLabel == "ICLR 2024 · Oral")
        #expect(VenueLookup.openReviewVenue("NeurIPS 2025 poster", id: "NeurIPS.cc/2025/Conference")?.fullLabel == "NeurIPS 2025")
        #expect(VenueLookup.openReviewVenue("CoRL 2024", id: "robot-learning.org/CoRL/2024/Conference")?.label == "CoRL 2024")
        #expect(VenueLookup.openReviewVenue("Accepted by TMLR", id: "TMLR")?.short == "TMLR")
        #expect(VenueLookup.openReviewVenue("ICRA 2026 Workshop S2S Poster", id: "IEEE.org/ICRA/2026/Workshop/S2S")?.label == "ICRA Workshop 2026")
        for bad in [("Submitted to ICLR 2026", "ICLR.cc/2026/Conference/Submission"), ("CoRR 2023", "dblp.org/journals/CORR/2023"), ("Rejected by TMLR", "TMLR/Rejected"), ("ICLR 2024 Conference Withdrawn Submission", "ICLR.cc/2024/Conference/Withdrawn_Submission")] {
            #expect(VenueLookup.openReviewVenue(bad.0, id: bad.1) == nil, "\(bad.0)")
        }
        let json = #"""
        {"notes":[{"forum":"2dnO3LLiJ1","content":{"title":{"value":"Vision Transformers Need Registers"},"venue":{"value":"ICLR 2024 oral"},"venueid":{"value":"ICLR.cc/2024/Conference"},"authors":{"value":["Timothée Darcet","Maxime Oquab"]}}},
         {"forum":"rUp1","content":{"title":{"value":"Vision Transformers Need Registers."},"venue":{"value":"ICLR 2024"},"venueid":{"value":"dblp.org/conf/ICLR/2024"},"authors":{"value":["Timothée Darcet"]}}},
         {"forum":"FXF","content":{"title":{"value":"Vision Transformers Need More Than Registers"},"venue":{"value":"CVPR 2026"},"venueid":{"value":"thecvf.com/CVPR/2026/Conference"},"authors":{"value":["Cheng Shi"]}}}]}
        """#
        let f = try #require(VenueLookup.parseOpenReview(Data(json.utf8), query: query(nil, "Vision Transformers Need Registers", ["Timothee Darcet"])))
        #expect(f.venues.map(\.fullLabel) == ["ICLR 2024 · Oral"] && f.venues[0].url == "https://openreview.net/forum?id=2dnO3LLiJ1")
        #expect(VenueLookup.parseOpenReview(Data(#"{"name":"ChallengeRequiredError","status":403}"#.utf8), query: query(nil, "x", [])) == nil)
    }

    @Test("按会议 / 期刊分组，预印本放最后")
    func grouping() {
        func paper(_ id: String, _ c: String?) -> Paper {
            var p = Paper(id: id, origin: .arxiv, title: id)
            if let c {
                var pub = Publication()
                pub.merge([VenueDetector.comment(c)!])
                p.publication = pub
            }
            return p
        }
        let g = PaperGrouping.venue.groups([paper("a", nil), paper("b", "CVPR 2024"), paper("c", "ICRA 2023"), paper("d", "CVPR 2023")], index: LibraryIndex())
        #expect(g.map(\.title) == ["CVPR", "ICRA", "预印本 / 未知"] && g[0].papers.count == 2)
    }

    @Test("手动标成预印本后，自动查到的只列在其他版本里")
    func manualPreprint() {
        var pub = Publication()
        pub.merge([Venue(short: "CVPR", name: "CVPR", year: 2024, kind: .conference, source: .comment)])
        pub.setManually(nil)
        #expect(pub.venue == nil && pub.manual && pub.others.map(\.short) == ["CVPR"])
        pub.merge([Venue(short: "ICCV", name: "ICCV", year: 2025, kind: .conference, source: .openAlex)])
        #expect(pub.venue == nil && pub.others.count == 2)
        pub.restoreAutomatic()
        #expect(pub.venue?.short == "CVPR" && !pub.manual && pub.others.map(\.short) == ["ICCV"])
    }

    @Test("手动填写的出处不被覆盖，恢复自动时去掉")
    func manualVenue() {
        var pub = Publication()
        pub.merge([Venue(short: "CoRL", name: "Conference on Robot Learning", year: 2024, kind: .conference, source: .openAlex)])
        pub.setManually(Venue(short: "RSS", name: "Robotics: Science and Systems", year: 2024, kind: .conference, source: .manual))
        pub.merge([Venue(short: "RSS", name: "Robotics: Science and Systems", year: 2024, kind: .conference, pages: "1–9", source: .crossref)])
        #expect(pub.venue?.short == "RSS" && pub.venue?.source == .manual && pub.venue?.pages == "1–9")
        #expect(pub.others.map(\.short) == ["CoRL"])
        pub.restoreAutomatic()
        #expect(pub.venue?.short == "CoRL")
    }

    @Test("首页读不到时下次再识别；规则升级后旧的本机结果先去掉")
    func localRules() {
        var pub = Publication()
        pub.applyLocal([], complete: false)
        #expect(pub == Publication())
        pub.applyLocal([Venue(short: "ICLR", name: "ICLR", kind: .conference, source: .comment)], complete: false)
        #expect(pub.venue?.short == "ICLR" && pub.rules == 0)
        pub.applyLocal([Venue(short: "ICLR", name: "ICLR", year: 2021, kind: .conference, source: .firstPage)], complete: true)
        #expect(pub.venue?.year == 2021 && pub.rules == VenueDetector.version)
        // 以前的规则认错了，联网查到的保留
        var old = Publication()
        old.merge([Venue(short: "WRONG", name: "WRONG", year: 2020, kind: .conference, source: .comment), Venue(short: "RA-L", name: "RA-L", year: 2023, kind: .journal, source: .crossref)])
        old.rules = VenueDetector.version - 1
        if old.rules > 0 {
            old.applyLocal([], complete: true)
            #expect(old.venue?.short == "RA-L" && old.others.isEmpty)
        }
    }

    @Test("多久自动复查一次")
    func recheck() {
        let now = Date(), day = 86400.0
        var p = Paper(id: "arxiv-2401.00001", origin: .arxiv, title: "T")
        p.arxivId = "2401.00001"
        p.published = now.addingTimeInterval(-200 * day)
        #expect(p.wantsVenueLookup(now: now) && p.isOldEnoughForTitleLookup(now: now))
        var pub = Publication()
        pub.checkedAt = now.addingTimeInterval(-10 * day)
        p.publication = pub
        #expect(!p.wantsVenueLookup(now: now))
        p.publication?.checkedAt = now.addingTimeInterval(-15 * day)
        #expect(p.wantsVenueLookup(now: now))
        p.publication?.venue = Venue(short: "CVPR", name: "CVPR", year: 2024, kind: .conference, source: .comment)
        #expect(!p.wantsVenueLookup(now: now))
        p.publication?.checkedAt = now.addingTimeInterval(-61 * day)
        #expect(p.wantsVenueLookup(now: now))
        p.origin = .local
        #expect(!p.wantsVenueLookup(now: now))
    }

    @Test("手动填写时的候选")
    func suggestions() {
        #expect(VenueTable.suggest("cvpr").first?.short == "CVPR")
        #expect(VenueTable.suggest("icra").first?.short == "ICRA")
        #expect(VenueTable.suggest("robotics and automation letters").contains { $0.short.contains("RA-L") })
        #expect(VenueTable.suggest(" ").isEmpty)
    }
}

/// 记下每个来源被问了哪几篇
private actor Asked {
    var alex = 0, crossref: [String] = [], review: [String] = []
    func askAlex() { alex += 1 }
    func askCrossref(_ id: String) { crossref.append(id) }
    func askReview(_ id: String) { review.append(id) }
}

private actor Results {
    var all: [String: VenueLookup.Found] = [:]
    func set(_ id: String, _ f: VenueLookup.Found) { all[id] = f }
}

@Suite("会议与期刊：一键检索")
struct VenueSearchTests {
    private func venue(_ short: String, _ source: Venue.Source) -> Venue { Venue(short: short, name: short, year: 2026, kind: .conference, source: source) }
    private func q(_ id: String) -> VenueLookup.Query { VenueLookup.Query(id: id, arxivId: "2601.0000" + id, doi: nil, title: "A sufficiently long title " + id, authors: ["Ada Lovelace"]) }

    /// 和应用里的完整检索一样：OpenAlex 没有结果才问 Crossref，还没有才问 OpenReview
    private func search(_ ids: [String], _ sources: VenueLookup.Sources) async -> (found: [String: VenueLookup.Found], problems: [String]) {
        let results = Results()
        let problems = await VenueLookup.run(ids.map(q), crossref: { _, f in f.venues.isEmpty }, thorough: false,
                                             openReviewIf: { _, f in f.venues.isEmpty }, sources: sources) { q, f in await results.set(q.id, f) }
        return (await results.all, problems)
    }

    @Test("已检索的标记：旧数据里没有，写出去能读回来")
    func coding() throws {
        let old = try JSONDecoder().decode(Publication.self, from: Data(#"{"rules":1,"manual":false,"others":[]}"#.utf8))
        #expect(old.searchedAt == nil)
        var pub = Publication()
        pub.searchedAt = Date(timeIntervalSince1970: 1_800_000_000)
        let back = try JSONDecoder().decode(Publication.self, from: JSONEncoder().encode(pub))
        #expect(back.searchedAt == pub.searchedAt && back == pub)
    }

    @Test("一键检索的范围：未检索的、还没有出处的、全部；没公开的本地论文和网页都不管")
    func scopes() {
        func paper(_ id: String, _ origin: PaperOrigin, arxiv: Bool = true, _ change: (inout Publication) -> Void = { _ in }) -> Paper {
            var p = Paper(id: id, origin: origin, title: id)
            if arxiv { p.arxivId = "2601.00001" }
            var pub = Publication()
            change(&pub)
            if pub != Publication() { p.publication = pub }
            return p
        }
        let now = Date()
        let list = [
            paper("new", .arxiv),
            paper("auto-only", .arxiv) { $0.checkedAt = now },                                    // 只自动问过 OpenAlex
            paper("searched-none", .arxiv) { $0.searchedAt = now },
            paper("searched-found", .arxiv) { $0.searchedAt = now; $0.merge([self.venue("ICLR", .openReview)]) },
            paper("stated", .arxiv) { $0.merge([self.venue("CVPR", .comment)]) },                 // 备注里写了出处，但还没联网检索过
            paper("manual", .arxiv) { $0.setManually(self.venue("RSS", .manual)) },
            paper("manual-preprint", .arxiv) { $0.setManually(nil) },
            paper("local-public", .local) { _ in },
            paper("local-private", .local, arxiv: false),
            paper("web", .web, arxiv: false),
        ]
        func ids(_ s: VenueSearchScope) -> [String] { list.filter { $0.isInVenueSearch(s) }.map(\.id) }
        #expect(ids(.unsearched) == ["new", "auto-only", "stated", "local-public"])
        #expect(ids(.unpublished) == ["new", "auto-only", "searched-none", "local-public"])
        #expect(ids(.all) == ["new", "auto-only", "searched-none", "searched-found", "stated", "manual", "manual-preprint", "local-public"])
        var doi = Paper(id: "local-doi", origin: .local, title: "t")
        doi.doi = "10.1000/x"
        #expect(doi.isInVenueSearch(.unsearched))
    }

    @Test("完整检索：前一个来源有结果就不再问后面的；都答复了才算查全")
    func complete() async {
        let asked = Asked()
        let iclr = venue("ICLR", .openReview), tro = venue("T-RO", .openAlex), icra = venue("ICRA", .crossref)
        let sources = VenueLookup.Sources(
            openAlex: { qs in await asked.askAlex(); return ["2601.00001": VenueLookup.Found(venues: [tro], citations: 7, answered: true)] },
            crossref: { q, _, _ in await asked.askCrossref(q.id); return VenueLookup.Found(venues: q.id == "2" ? [icra] : [], answered: true) },
            openReview: { q in await asked.askReview(q.id); return VenueLookup.Found(venues: q.id == "3" ? [iclr] : [], answered: true) })
        let r = await search(["1", "2", "3", "4"], sources)
        #expect(r.problems.isEmpty)
        #expect(await asked.alex == 1)
        #expect(await asked.crossref == ["2", "3", "4"])
        #expect(await asked.review == ["3", "4"])
        #expect(r.found["1"]?.venues == [tro] && r.found["2"]?.venues == [icra] && r.found["3"]?.venues == [iclr] && r.found["4"]?.venues == [])
        #expect(r.found.values.allSatisfy { $0.complete && $0.answered })
        #expect(r.found["1"]?.citations == 7)
    }

    @Test("OpenReview 要求人机验证：不再继续问它；需要它的那些不算查全，下次还会查")
    func reviewBlocked() async {
        let asked = Asked()
        let tro = venue("T-RO", .openAlex)
        let sources = VenueLookup.Sources(
            openAlex: { _ in ["2601.00001": VenueLookup.Found(venues: [tro], answered: true)] },
            crossref: { _, _, _ in VenueLookup.Found(answered: true) },
            openReview: { q in await asked.askReview(q.id); throw ArxivBlocked(until: Date().addingTimeInterval(3600), site: "OpenReview") })
        let r = await search(["1", "2", "3"], sources)
        #expect(await asked.review == ["2"])
        #expect(r.problems.count == 1)
        #expect(r.found["1"]?.complete == true)                    // OpenAlex 已经有结果，本来就不用问 OpenReview
        #expect(r.found["2"]?.complete == false && r.found["3"]?.complete == false)
        #expect(r.found["2"]?.answered == true)                    // 别的来源答复了：自动复查的时间照常记
    }

    @Test("OpenAlex 或 Crossref 没答复：不算查全")
    func othersDown() async {
        let down = VenueLookup.Sources(
            openAlex: { _ in throw ArxivBlocked(until: Date().addingTimeInterval(3600), site: "OpenAlex") },
            crossref: { _, _, _ in VenueLookup.Found(answered: true) },
            openReview: { _ in VenueLookup.Found(answered: true) })
        let a = await search(["1"], down)
        #expect(a.found["1"]?.complete == false && a.problems.count == 1)
        let slow = VenueLookup.Sources(
            openAlex: { _ in [:] },
            crossref: { _, _, _ in throw URLError(.timedOut) },
            openReview: { _ in VenueLookup.Found(answered: true) })
        let b = await search(["1", "2"], slow)
        #expect(b.found["1"]?.complete == false && b.found["2"]?.complete == false)
        // OpenReview 答复了，所以“查过”照常记（至少一个来源正常返回）；只是不算查全
        #expect(b.found["1"]?.answered == true)
    }

    @Test("单篇手动查询：三个来源都问")
    func manualAsksAll() async {
        let asked = Asked()
        let tro = venue("T-RO", .openAlex)
        let sources = VenueLookup.Sources(
            openAlex: { _ in ["2601.00001": VenueLookup.Found(venues: [tro], answered: true)] },
            crossref: { q, _, thorough in await asked.askCrossref(q.id + (thorough ? "+" : "")); return VenueLookup.Found(answered: true) },
            openReview: { q in await asked.askReview(q.id); return VenueLookup.Found(answered: true) })
        let results = Results()
        _ = await VenueLookup.run([q("1")], crossref: { _, _ in true }, thorough: true, openReviewIf: { _, _ in true }, sources: sources) { q, f in await results.set(q.id, f) }
        #expect(await asked.crossref == ["1+"])
        #expect(await asked.review == ["1"])
        #expect(await results.all["1"]?.complete == true)
    }
}
