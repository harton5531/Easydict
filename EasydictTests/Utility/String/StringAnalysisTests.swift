//
//  StringAnalysisTests.swift
//  EasydictTests
//
//  Created by Claude on 2025/1/30.
//  Copyright © 2025 izual. All rights reserved.
//

@testable import Easydict
import Foundation
import Testing

/// Tests for String analysis extensions
@Suite("String Analysis", .tags(.utilities, .unit))
struct StringAnalysisTests {
    @Test("Single word lookups distinguish words from phrases and sentences")
    func lookupWord() {
        for text in ["Apple", " don't ", "well-known", "café", "苹果"] {
            #expect((text as NSString).isLookupWord)
        }
        for text in ["", "good morning", "Good. Let's keep it that way.", "Stop!", "你好，世界。", "123"] {
            #expect(!(text as NSString).isLookupWord)
        }
    }

    @Test("Word count with NLTokenizer")
    func wordCount() {
        #expect("hello world".wordCount == 2)
        #expect("The quick brown fox".wordCount == 4)
        #expect("Hello, world!".wordCount == 2)
        #expect("".wordCount == 0)
        #expect("こんにちは".wordCount == 1)
        #expect("你好世界".wordCount > 2)
    }

    @Test("Word at character index", arguments: [
        (0, "Hello"),
        (6, "world"),
        (11, nil),
        (12, "test"),
        (-1, nil),
        (100, nil),
    ])
    func wordAtIndex(index: Int, expected: String?) {
        #expect("Hello world test".word(at: index) == expected)
        #expect("".word(at: 0) == nil)
    }

    @Test("Dictionary query detection", arguments: [
        ("hello", Language.english, 3, true),
        ("world", .english, 1, true),
        ("hel", .english, 2, true),
        ("hello world", .english, 3, false),
        ("supercalifragilisticexpialidocious", .english, 20, false),
        ("你好", .simplifiedChinese, 5, true),
        ("世界", .simplifiedChinese, 4, true),
        ("你好世界!!", .simplifiedChinese, 5, false),
    ])
    func dictionaryQueryDetection(text: String, language: Language, maxWordCount: Int, expected: Bool) {
        #expect(text.queryType(language: language, maxWordCount: maxWordCount).contains(.dictionary) == expected)
    }

    @Test("Sentence query detection", arguments: [
        ("Hello world, how are you today?", Language.english, true),
        ("This is a test", .english, true),
        ("SingleWord", .english, false),
        ("你好世界", .simplifiedChinese, false),
    ])
    func sentenceQueryDetection(text: String, language: Language, expected: Bool) {
        #expect(text.queryType(language: language, maxWordCount: 1).contains(.sentence) == expected)
    }
}
