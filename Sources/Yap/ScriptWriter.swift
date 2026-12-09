import Foundation

/// Turns text into what a voice should actually say, with a small language
/// model: formulas and symbols in words, abbreviations spelled out, citations
/// and footnote marks dropped. Needed because TTS models such as Gemini read
/// their input verbatim.
///
/// The chunk's sentences are sent as numbered segments and come back as the
/// same segments, so the panel can still highlight the original sentence
/// while the rewritten one is spoken.
enum ScriptWriter {
    struct Script {
        /// What to send to the voice.
        let text: String
        /// One spoken version per sentence of the chunk, when the model kept
        /// the segments apart; nil when it didn't (timing is then estimated
        /// over the whole chunk).
        let segments: [String]?
    }

    static let separator = "§§§"

    static let prompt = """
        You prepare text for a text-to-speech voice. Rewrite the input exactly as it should be spoken aloud, and \
        output nothing else: no preface, no notes, no quotes.
        Rules:
        - Keep the input's language; never translate. Keep wording, order and meaning. Do not summarize, shorten, \
        explain or add anything.
        - Formulas, equations, symbols and units: write them the way a lecturer would say them in that language \
        (x² → "x squared" / "x hoch zwei"; ≤ → "less than or equal to" / "kleiner gleich"; α → "alpha"; \
        5 km/h → "five kilometres per hour" / "fünf Kilometer pro Stunde"; 3.5 → "3.5", digits are fine).
        - Abbreviations that are read as words: spell them out (e.g. → "for example", z. B. → "zum Beispiel", \
        bzw. → "beziehungsweise", Fig. 3 → "Figure 3", Abb. 3 → "Abbildung 3"). Keep acronyms that are spoken \
        letter by letter (USA, API, KI, GPU).
        - Citation markers, reference numbers, footnote marks, DOIs and URLs: leave them out. Keep an author's \
        name only when the sentence needs it to make sense.
        - Code, file names, commands and identifiers: say them briefly the way a developer would read them aloud.
        - The input is split into segments by lines containing only "\(separator)". Output the same number of \
        segments, in the same order, separated by the same lines. Never merge, split, drop or reorder segments.
        """

    static func rewrite(_ chunk: Chunk, baseURL: String, apiKey: String, model: String) async -> Script? {
        let source = chunk.text as NSString
        let sentences = chunk.sentences.map { source.substring(with: $0.spoken) }
        let input = sentences.joined(separator: "\n\(separator)\n")

        guard let url = apiURL(baseURL, "chat/completions") else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 25
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Yap", forHTTPHeaderField: "X-Title")
        let body: [String: Any] = [
            "model": model,
            "temperature": 0,
            "max_tokens": max(400, chunk.text.count),
            "messages": [["role": "system", "content": prompt], ["role": "user", "content": input]],
        ]
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)

        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any],
              let content = message["content"] as? String else { return nil }

        let parts = content.components(separatedBy: separator)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        let text = parts.filter { !$0.isEmpty }.joined(separator: " ")
        // A reply that is far shorter or longer than the input went off the rails.
        let ratio = Double(text.count) / Double(max(chunk.text.count, 1))
        guard !text.isEmpty, ratio > 0.3, ratio < 3 else { return nil }
        let kept = parts.count == sentences.count && !parts.contains(where: \.isEmpty)
        return Script(text: text, segments: kept ? parts : nil)
    }
}
