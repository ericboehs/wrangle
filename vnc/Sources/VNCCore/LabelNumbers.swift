import Foundation

/// A folded token still points at the original OCR words, even for a four-word number.
enum LabelNumbers {
    static let small = Dictionary(uniqueKeysWithValues:
        "zero one two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen sixteen seventeen eighteen nineteen"
            .split(separator: " ").enumerated().map { (String($0.element), $0.offset) })
    static let tens = Dictionary(uniqueKeysWithValues:
        "twenty thirty forty fifty sixty seventy eighty ninety"
            .split(separator: " ").enumerated().map { (String($0.element), ($0.offset + 2) * 10) })

    static func pair(_ word: String) -> Int? {
        guard let cut = word.firstIndex(where: { "-‐‑".contains($0) }),
              let ten = tens[String(word[..<cut])], let one = small[String(word[word.index(after: cut)...])],
              (1...9).contains(one) else { return nil }
        return ten + one
    }

    static func possible(_ words: [String]) -> Bool {
        words.contains { small[$0] != nil || tens[$0] != nil || $0 == "hundred" || pair($0) != nil || $0.first?.isNumber == true }
    }

    static func fold(_ words: [String]) -> (tokens: [String], starts: [Int]) {
        var result = [String](), starts = [Int]()
        var i = 0
        func belowHundred(_ index: Int) -> (value: Int, length: Int)? {
            guard index < words.count else { return nil }
            let word = words[index]
            if let n = small[word] ?? pair(word) { return (n, 1) }
            guard let ten = tens[word] else { return nil }
            if index + 1 < words.count, let one = small[words[index + 1]], (1...9).contains(one) { return (ten + one, 2) }
            return (ten, 1)
        }
        while i < words.count {
            starts.append(i)
            let word = words[i]
            if i + 1 < words.count, words[i + 1] == "hundred", let n = word == "a" ? 1 : small[word], (1...9).contains(n) {
                i += 2
                let next = i < words.count && words[i] == "and" ? i + 1 : i
                if let tail = belowHundred(next), tail.value != 0 {
                    result.append(String(n * 100 + tail.value))
                    i = next + tail.length
                } else { result.append(String(n * 100)) }
            } else if let part = belowHundred(i) {
                result.append(String(part.value))
                i += part.length
            } else {
                if word.contains(","), word.wholeMatch(of: /[0-9]{1,3}(?:,[0-9]{3})+/) != nil {
                    result.append(word.replacing(",", with: ""))
                } else { result.append(word) }
                i += 1
            }
        }
        return (result, starts + [i])
    }
}
