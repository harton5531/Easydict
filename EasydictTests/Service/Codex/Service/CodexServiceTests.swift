//
//  CodexServiceTests.swift
//  EasydictTests
//
//  Copyright © 2026 izual. All rights reserved.
//

import AVFoundation
@testable import Easydict
import Testing

@Suite("CodexService", .serialized)
struct CodexServiceTests {
    @Test("Heart generates a playable example and reuses the WAV", .tags(.requiresLocalEnvironment))
    @MainActor
    func kokoroExamplePlayback() async throws {
        let sentence = "I eat an apple every morning before breakfast."
        let cache = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: cache) }
        let speech = KokoroSpeech(cache: cache)
        let file = try await speech.audio(sentence)
        let clip = try AVAudioPlayer(contentsOf: file)
        #expect(clip.duration > 1)
        let cached = try await speech.audio(sentence)
        #expect(cached == file)
        let service = CodexService()
        let player = try #require(service.audioPlayer)
        player.playCodexExample(sentence)
        defer { player.stop() }
        for _ in 0 ..< 100 {
            try await Task.sleep(for: .milliseconds(100))
            if let av = player.value(forKey: "player") as? AVPlayer, av.currentTime().seconds > 0 { break }
        }
        let av = try #require(player.value(forKey: "player") as? AVPlayer)
        let asset = try #require(av.currentItem?.asset as? AVURLAsset)
        #expect(asset.url.isFileURL && asset.url.pathExtension == "wav")
        #expect(av.currentTime().seconds > 0)
        player.stop()
        #expect(!player.isPlaying)
    }

    @Test("Word usage is limited to English words translated into Chinese")
    func wordUsageScope() {
        func prompt(_ text: String, to: Language = .simplifiedChinese) -> String? {
            CodexWordUsage.prompt(for: ChatQueryParam(
                text: text, sourceLanguage: .english, targetLanguage: to,
                queryType: .translation, enableSystemPrompt: true
            ))
        }
        #expect(prompt("Apple")?.contains("Apple") == true)
        #expect(prompt("train", to: .traditionalChinese)?.contains("Traditional Chinese") == true)
        #expect(prompt("The train leaves at nine.") == nil)
        #expect(prompt("Apple", to: .english) == nil)
    }

    @Test("Only the English example is playable, and only after completion")
    @MainActor
    func wordUsageStreaming() {
        let result = QueryResult()
        result.expectsWordUsage = true
        let text = """
        苹果
        I ate an apple after lunch.
        午饭后我吃了一个苹果。

        apple pie — 苹果派
        apple juice — 苹果汁
        apple tree — 苹果树
        """
        #expect(result.updateWordUsage(text, finished: false) == "苹果")
        #expect(result.wordUsage == nil)
        result.translatedResults = [result.updateWordUsage(text, finished: true)]
        #expect(result.copiedText == "苹果")
        #expect(result.wordUsage?.example == "I ate an apple after lunch.")
        #expect(result.wordUsage?.translation == "午饭后我吃了一个苹果。")
        #expect(result.wordUsage?.collocations.count == 3)
        result.reset()
        #expect(result.wordUsage == nil && !result.expectsWordUsage)
        let malformed = "苹果\n例句缺失"
        #expect(result.updateWordUsage(malformed, finished: true) == malformed)
        #expect(result.wordUsage == nil)
    }

    @Test("parseModelList strips retired minimal effort and captures capabilities")
    func parseModelList() {
        let pages: [[String: Any]] = [
            [
                "data": [
                    [
                        "model": "gpt-6.2-sol",
                        "displayName": "GPT-6.2-Sol",
                        "isDefault": true,
                        "serviceTiers": [["id": "priority"]],
                        "inputModalities": ["text", "image"],
                        "supportedReasoningEfforts": [
                            ["reasoningEffort": "minimal"],
                            ["reasoningEffort": "low"],
                            ["reasoningEffort": "high"],
                        ],
                    ],
                    [
                        "model": "text-only-codex",
                        "inputModalities": ["text"],
                        "supportedReasoningEfforts": [
                            ["reasoningEffort": "default"],
                        ],
                    ],
                    [
                        "model": "hidden-model",
                        "hidden": true,
                    ],
                ],
            ],
        ]

        let models = CodexAppServer.parseModelList(from: pages)
        #expect(models.count == 2)
        #expect(models[0].id == "gpt-6.2-sol")
        #expect(models[0].isDefault)
        #expect(models[0].supportsFastMode == true)
        #expect(models[1].supportsFastMode == false)
        #expect(models[0].supportsImages)
        #expect(models[0].supportedReasoningEfforts == ["low", "high"])
        #expect(models[1].id == "text-only-codex")
        #expect(!models[1].supportsImages)
        #expect(models[1].supportedReasoningEfforts.isEmpty)
    }

    @Test("CodexMCPIsolation extracts server headers, disabling flags, and sandbox validation")
    func mcpIsolation() throws {
        let isolation = CodexMCPIsolation()
        let toml = """
        [mcp_servers.alpha]
        command = "alpha"

        [mcp_servers."beta-server".env]
        KEY = "VALUE"
        """
        let names = isolation.configuredServerNames(in: toml)
        #expect(names == ["alpha", "beta-server"])
        #expect(try isolation.disablingArguments(for: names) == [
            "-c",
            #"mcp_servers={"alpha"={enabled=false},"beta-server"={enabled=false}}"#,
        ])

        let validThread: [String: Any] = [
            "thread": ["id": "thr-1", "ephemeral": true],
            "sandbox": ["type": "readOnly", "networkAccess": false],
            "approvalPolicy": "never",
        ]
        #expect(isolation.acceptsThread(validThread))
        let networkedThread: [String: Any] = [
            "thread": ["id": "thr-1", "ephemeral": true],
            "sandbox": ["type": "readOnly", "networkAccess": true],
            "approvalPolicy": "never",
        ]
        #expect(!isolation.acceptsThread(networkedThread))
    }
}
