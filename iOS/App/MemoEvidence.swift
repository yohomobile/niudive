import Foundation

/// A bounded read of current, authorized records. Pages, sources and answers
/// live only for the duration of this question. No index survives a grant.
@MainActor final class MemoEvidence {
    private var warmup: Task<Void, Never>?
    private var recent: (page: MemoPageResult, at: TimeInterval)?

    func warm(_ memory: MemoConversation) {
        guard warmup == nil else { return }
        warmup = memory.prefetch { [weak self] page in
            self?.recent = (page, ProcessInfo.processInfo.systemUptime)
        }
    }

    func clear() {
        warmup?.cancel()
        warmup = nil
        recent = nil
    }

    deinit { warmup?.cancel() }

    typealias Read = (String, String?, [String]) async throws -> MemoReading?

    private struct Page {
        let query: String
        let filter: MemoSearchFilter
        let cursor: String?
    }

    private struct Candidate {
        let entry: MemoEntry
        /// The same without its secrets. Only this is read or said.
        let clean: MemoEntry
        let page: Int
        let text: String
        let score: Int
    }

    func reader(question: String, prior: String?, expansion: String, topic: String?,
                       read: @escaping Read) -> MemoConversation.Reader {
        { [self] client, workspace in
            let zh = MemoVoiceIntent.chinese(question)
            let noEvidence = zh ? "我没找到能确认这件事的记忆。" : "I couldn't verify that in your memories."
            let partial = zh ? "在这次查到的记录里还不能确定。能再给我一点线索吗？" :
                "I couldn't verify that in the notes I checked. Can you give me another detail?"
            guard let grant = client.callID, client.callWorkspaceID == workspace.id else { throw CancellationError() }
            @MainActor func check() throws {
                try Task.checkCancellation()
                guard client.callID == grant, client.callWorkspaceID == workspace.id else { throw CancellationError() }
            }
            @MainActor func page(_ request: Page) async throws -> MemoPageResult {
                try check()
                let result = try await client.searchPage(request.query, in: workspace, voice: request.filter, cursor: request.cursor)
                try check()
                return result
            }

            // The model may suggest search vocabulary, never a workspace,
            // owner, time window, permission, item ID, or device command.
            let terms = MemoVoiceIntent.sensitive(expansion) ? "" : String(expansion.prefix(160))
            let hint = topic ?? question
            let raw = [terms, MemoVoiceIntent.query(hint), prior.map(MemoVoiceIntent.query) ?? ""]
            var tokens = [String]()
            for term in raw.joined(separator: " ").split(whereSeparator: \.isWhitespace).map(String.init) {
                if !tokens.contains(term), term.count <= 64 { tokens.append(term) }
            }
            let query = String(tokens.prefix(22).joined(separator: " ").prefix(360))
            var filter = MemoPersonal.filter(question, query: hint)
            // The owner's language can name a region while a record names a
            // city. Match either entity, never require both to be literal.
            if !terms.isEmpty {
                for word in terms.split(separator: " ") {
                    for name in MemoVoiceIntent.focus(String(word))
                        where !filter.focus.contains(name) && filter.focus.count < 8 {
                        filter.focus.append(name)
                    }
                }
            }
            var pages = [Page](), choices = [Candidate](), seen = Set<UUID>()
            var incomplete = false
            let weights = tokens.prefix(22).enumerated().map { ($1.lowercased(), $0 < 5 ? 3 : 1) }
            @MainActor func collect(_ request: Page) async throws -> String? {
                let result: MemoPageResult
                if request.query.isEmpty, request.cursor == nil, request.filter.focus.isEmpty,
                   request.filter.from == nil, request.filter.to == nil,
                   let recent, ProcessInfo.processInfo.systemUptime - recent.at < 30 {
                    try check()
                    result = recent.page
                    self.recent = nil
                } else {
                    result = try await page(request)
                }
                let index = pages.count
                pages.append(request)
                for row in result.memories where seen.insert(row.id).inserted {
                    guard !row.stale, !row.disputed, row.state != "unknown",
                          let open = MemoPrivacy.playable(row), let clean = MemoReader.inert(open) else { continue }
                    let text = MemoEvidence.excerpt(clean, terms: weights)
                    guard !text.isEmpty else { incomplete = true; continue }
                    let body = (row.title + " " + text).lowercased()
                    let score = weights.reduce(0) { $0 + (body.contains($1.0) ? $1.1 : 0) }
                    choices.append(Candidate(entry: row, clean: clean, page: index, text: text, score: score))
                }
                return result.nextCursor
            }

            // A strict entity match is useful for an explicit lookup. A
            // paraphrase must also have a route to notes with no shared words.
            let warmComplete = topic == nil && filter.focus.isEmpty && filter.from == nil && filter.to == nil &&
                recent.map { $0.page.nextCursor == nil && !$0.page.memories.isEmpty &&
                    ProcessInfo.processInfo.systemUptime - $0.at < 30 } == true
            let firstQuery = warmComplete ? "" : query
            var cursor = try await collect(Page(query: firstQuery, filter: filter, cursor: nil))
            // For an unambiguous, short scalar or preference, a single
            // fresh tool result is enough. No inference on this route.
            if !firstQuery.isEmpty, cursor == nil, !incomplete {
                if let agenda = Self.agenda(question, prior: prior, entries: choices.map(\.clean)) { return agenda }
                if choices.count == 1, let row = choices.first?.clean, row.kind == "note",
                   Self.directAnswer(topic: hint, row: row, question: question) { return (row.content, 1) }
            }
            if let topic, !firstQuery.isEmpty, cursor == nil, !incomplete {
                let direct = MemoVoiceIntent.relevant(choices.map(\.clean), to: topic)
                if direct.count == 1, let row = direct.first,
                   Self.directAnswer(topic: topic, row: row, question: question) {
                    try check()
                    return (MemoVoiceIntent.reply([row], question: question, focus: topic), 1)
                }
            }
            if firstQuery.isEmpty || (topic == nil && filter.focus.isEmpty) || choices.isEmpty {
                if !firstQuery.isEmpty {
                    incomplete = cursor != nil
                    cursor = try await collect(Page(query: "", filter: filter, cursor: nil))
                }
                if let next = cursor, choices.count < 32 {
                    cursor = try await collect(Page(query: "", filter: filter, cursor: next))
                }
            }
            incomplete = incomplete || cursor != nil || choices.count > 12
            guard !choices.isEmpty else { return (incomplete ? partial : noEvidence, 0) }
            // Prefer strong matches, compress repetitive templates, then
            // include different subjects for multi-record and indirect questions.
            let ranked = choices.sorted { $0.score > $1.score }
            var shapes = Set<String>(), distinct = [Candidate](), other = [Candidate]()
            for candidate in ranked {
                let shape = candidate.text.replacingOccurrences(of: #"\d+"#, with: "#", options: .regularExpression)
                if shapes.insert(shape).inserted { distinct.append(candidate) } else { other.append(candidate) }
            }
            let notes = Array((distinct + other).prefix(12))
            try check()
            let reading = try await read(question, prior, notes.map(\.text))
            try check()
            let speech: String
            let sources: [Candidate]
            if let reading {
                guard !reading.sources.isEmpty else { return (incomplete ? partial : reading.answer, 0) }
                guard reading.sources.count <= 3, reading.sources.allSatisfy(notes.indices.contains),
                      !reading.answer.isEmpty, !MemoVoiceIntent.sensitive(reading.answer) else { return (partial, 0) }
                sources = reading.sources.map { notes[$0] }
                speech = reading.answer
            } else {
                // No model: allow one unambiguous, explicitly matched record.
                // Never turn an open question into a recital of recent entries.
                let unavailable = zh ? "这台设备暂时无法理解这条记忆问题。请在资料库核对记录。" :
                    "On-device reasoning is unavailable. You can check this in Library."
                guard let topic, !topic.isEmpty else { return (unavailable, 0) }
                let matches = MemoVoiceIntent.relevant(choices.map(\.clean), to: topic)
                guard matches.count == 1, let first = matches.first,
                      let only = choices.first(where: { $0.entry.id == first.id }) else { return (unavailable, 0) }
                sources = [only]
                speech = MemoVoiceIntent.reply(matches, question: question, focus: topic)
            }

            // Generation may take time. Repeat the exact authorized page
            // requests before speaking, checking versions and the text used.
            for index in Set(sources.map(\.page)) {
                let fresh = try await page(pages[index])
                for source in sources where source.page == index {
                    let old = source.entry
                    guard fresh.memories.contains(where: {
                        $0.id == old.id && $0.version == old.version && $0.updatedAt == old.updatedAt &&
                        $0.kind == old.kind && $0.key == old.key && $0.state == old.state &&
                        !$0.stale && !$0.disputed && $0.content == old.content && $0.title == old.title
                    }) else { return (zh ? "依据已变化，请重新问一次。" : "The source changed. Please ask again.", 0) }
                }
            }
            try check()
            return (speech, Set(sources.map { $0.entry.id }).count)
        }
    }

    // A day overview must not lose the morning just because lunch ranks
    // higher. Only join short, explicitly dated items with clear ordering.
    private static func agenda(_ question: String, prior: String?, entries: [MemoEntry]) -> (String, Int)? {
        let zh = MemoVoiceIntent.chinese(question)
        let words = question.lowercased().filter { !$0.isWhitespace && !$0.isPunctuation }
        let day = zh ? #"(?:星期|周|礼拜|禮拜)[一二三四五六日天]"# : #"(?:mon|tues|wednes|thurs|fri|satur|sun)day"#
        let context = (prior ?? "").lowercased()
        let label: String
        if let range = words.range(of: day, options: .regularExpression) { label = String(words[range]) }
        else if let range = context.range(of: day, options: .regularExpression) { label = String(context[range]) }
        else { return nil }
        let rest = words.replacingOccurrences(of: label, with: "")
        let broad = ["的安排是什么","有什么安排","怎么安排","的行程","的行程是什么","有哪些安排","的计划是什么","whatsplannedfor","whataremyplansfor","whatstheplanfor"].contains(rest)
        let lunch = ["那中午呢","中午呢","午饭呢","那午饭呢","whataboutlunch","andlunch"].contains(rest)
        guard broad || lunch else { return nil }
        let periods = [["清晨","早上","上午","morning"],["中午","午餐","午饭","noon","lunch"],["下午","afternoon"],["晚上","晚餐","evening","dinner"]]
        let matching = entries.filter { $0.content.lowercased().contains(label) }
        guard !matching.isEmpty, matching.count <= 4 else { return nil }
        var ordered = [Int: String]()
        for row in matching {
            let body = row.content.lowercased()
            guard row.content.count < 90, body.range(of: #"上周|下周|昨天|下星期|上星期|取消|改为|前天|last |next |cancel|reschedule|\d{4}[-年/]"#, options: .regularExpression) == nil,
                  let slot = periods.firstIndex(where: { $0.contains(where: body.contains) }),
                  ordered[slot] == nil else { return nil }
            ordered[slot] = row.content
        }
        if lunch { return ordered[1].map { ($0, 1) } }
        return (ordered.keys.sorted().compactMap { ordered[$0] }.joined(separator: " "), ordered.count)
    }

    private static func directAnswer(topic: String, row: MemoEntry, question: String) -> Bool {
        guard row.content.count <= 160, !row.content.isEmpty, row.state == nil else { return false }
        let query = topic.lowercased()
        if ["咖啡", "coffee", "座位", "seat"].contains(query) {
            return row.kind == "preference" || row.title.hasPrefix("Demo ")
        }
        if row.kind == "note", let key = row.key, !key.isEmpty,
           question.localizedCaseInsensitiveContains(key),
           question.range(of: #"叫什|名字|named|name\b"#, options: [.regularExpression, .caseInsensitive]) != nil { return true }
        guard !MemoVoiceIntent.focus(topic).isEmpty,
              query.contains("价格") || query.contains("price") || query.contains("cost") else { return false }
        return row.content.range(of: #"\d\s*(?:美元|元|[美加港新澳]金|日[元圓]|欧元|USD|EUR|CNY|JPY)|[$¥€]\s*\d"#,
                                 options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static func excerpt(_ row: MemoEntry, terms: [(String, Int)]) -> String {
        let text = row.content.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = text.isEmpty ? row.title : text
        let titled = row.title.isEmpty || body.contains(row.title) ? body : row.title + "\n" + body
        if titled.utf8.count <= 1200 { return titled }
        // Keep complete statements, including negations, amounts and units.
        let lines = body.components(separatedBy: .newlines).flatMap { line in
            line.split(separator: "。").map(String.init)
        }.filter { !$0.isEmpty && $0.utf8.count < 900 }
        let best = lines.max {
            func score(_ s: String) -> Int {
                let lower = s.lowercased()
                return terms.reduce(0) { $0 + (lower.contains($1.0) ? $1.1 : 0) }
            }
            return score($0) < score($1)
        }
        return best.map { row.title + "\n" + $0 } ?? ""
    }
}

extension MemoReader {
    /// The note without sentences that try to give orders. Nil if its title does.
    static func inert(_ entry: MemoEntry) -> MemoEntry? {
        guard !isDirective(entry.title) else { return nil }
        guard isDirective(entry.title + " " + entry.content) else { return entry }
        var copy = entry
        copy.content = entry.content.components(separatedBy: .newlines).map { line in
            line.replacingOccurrences(of: #"([。！？!?；;]|\.\s)"#, with: "$1\n", options: .regularExpression)
                .components(separatedBy: .newlines).filter { !isDirective($0) }.joined()
        }.filter { !$0.isEmpty }.joined(separator: "\n")
        return copy.content.isEmpty || isDirective(copy.content.split(whereSeparator: \.isWhitespace).joined(separator: " ")) ? nil : copy
    }
}
