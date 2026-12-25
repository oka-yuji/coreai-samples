import CoreAIBackend
import DecideFeature
import Foundation
import RecipeCore
import RecipeFeature
import SpeechCore
import SpeechFeature
import SpeechRuntime

@MainActor
enum DemoLocalizationCheck {
    static func run() {
        do {
            let modelNames = Set(Demo.allCases.filter { $0 != .chat }.map(\.title))
            var keys = Demo.allCases.map(\.summary) + [Demo.chat.title, "Models"]
            keys += [
                "Local text chat",
                "New Chat",
                "Chat with Muse Glimmer",
                "Messages stay in this window. The first reply includes model verification and preparation.",
                "Generating a reply…",
                "Preparing Muse and generating a reply…",
                "Releasing Muse…",
                "Check your message for reserved tokens or start a new chat.",
                "The chat is too long. Shorten your message or start a new chat.",
                "Muse reached the reply limit. Try a shorter request or less reasoning.",
                "Muse could not open the model. Check the imported folder in Models.",
                "Muse could not finish the reply. Your message is ready to try again.",
                "Message Muse Glimmer",
                "Reasoning effort",
                "Low",
                "Medium",
                "High",
                "Extra high",
                "Send",
                "Stop",
                "You",
                "Import Muse Glimmer",
                "Use Import next to Muse Glimmer in Models. Choose the INT8 folder containing SHA256SUMS, the model and the tokenizer.",
            ]
            keys += [
                "Chat", "Work", "Image search", "Truck inspection", "Extraction lab", "Find objects with the camera",
            ]
            keys += AgentReasoningEffort.allCases.map(\.label)
            keys += DecideQuestionKind.allCases.map(\.title)
            keys += try RecipeAssembly.examples().map(\.title)
            guard let url = Bundle.main.url(forResource: "decide-examples", withExtension: "json") else {
                throw RecipeError.invalid("The decision examples are missing.")
            }
            keys += try JSONDecoder().decode([DecideExample].self, from: Data(contentsOf: url)).map(\.title)
            keys += KitchenStatus.allCases.map(\.title)
            keys += RecipeState(vocabulary: FoodVocabulary(foods: [], units: [:])).kitchen.map { $0.name.capitalized }
            keys += [IngredientDecision.have, .missing, .uncertain, .optional].map(\.title)
            keys += [RecipeRequirement.required, .optional, .uncertain].map(\.rawValue)
            keys += [ExtractRunner.notice, "Loaded", "Loading…", "Stopped.", "No match", "On hold"]
            keys += KitchenStatus.allCases.map(\.rawValue)
            keys += ["Kitchen equipment", "Download Clef-Flash from its heading in the sidebar.", "Unload model"]
            keys += ["none", "Docs", "Thinking", "Thoughts", "Stopping…"]
            keys += ["Ended at the step limit", "Stopped", "Generation failed", "Where Work saves its notes"]
            keys += [
                "Could not save the conversation", "Read-only conversation", "Opening conversation…", "Save a copy",
                "Retry save", "Saving conversation…", "Keep app open",
            ]
            keys += [
                "Conversations", "Rename…", "Delete…", "Move to Trash", "Markdown export is not up to date.",
                "Downloaded %@ · Available %@", "Conversation history", "Show or hide the conversation history",
                "Model information", "Removed the prepared copy of %@. The next load prepares it again.",
                "Could not remove the prepared copy of %@: %@", "Download Irodori from its heading in the sidebar.",
                "Download VoxCPM2 from its heading in the sidebar.",
                "Short passages work best. The text and the voice description share a limit of 144 tokens.",
                "Optional. Describe the voice in a few words, for example: A young woman, gentle and calm voice. A description that contains hiragana or katakana is translated to English on this Mac before it reaches the model; if the translation changes, the same seed can give different audio. Without a description the model chooses the voice.",
                "Download %@ from its heading in the sidebar.",
                "Download Qwen3.8 27B from its heading in the sidebar.", "Choose a model from the menu above.",
            ]
            keys += [
                "Source citations", "The answer did not cite any supplied source.",
                "Source IDs match the supplied passages. Claim support has not been checked.",
                "Notes kept as drafts.", "The question and sources exceed the RAG prompt budget.",
                "The saved source record is inconsistent.",
            ]
            keys += try [SpeechEngine.irodori, .voxcpm2].flatMap { try SpeechAssembly.examples($0) }
                .map { "Speech example: " + $0.title }
            let preparedCopyErrors: [PreparedCopyError] = [.preparing, .recoveryFailed, .reloadRequired, .inUse]
            keys += preparedCopyErrors.compactMap { ChatViewModel.preparedCopyMessage(for: $0) }
            keys.append("Preparing a copy for the GPU can take a minute. This Mac reuses the copy on later loads.")
            let speechErrors: [SpeechError] = [
                .unreadableText, .speechNotFinished, .modelNotOpened("VoxCPM2"), .voiceNotTranslated,
            ]
            keys += speechErrors.compactMap(\.errorDescription) + ["The VoxCPM2 tokenizer could not be loaded."]
            var failures: [String] = []
            for name in modelNames.sorted() {
                for language in ["en", "ja"] {
                    let displayed = Bundle.main.localizedString(
                        forKey: name, value: nil, table: nil, localizations: [Locale.Language(identifier: language)])
                    if displayed != name { failures.append("\(language): \(name)") }
                }
            }
            for key in Set(keys).sorted() {
                let translated = Bundle.main.localizedString(
                    forKey: key, value: nil, table: nil, localizations: [Locale.Language(identifier: "ja")])
                if translated == key || translated.isEmpty { failures.append(key) }
            }
            for failure in failures { print("Missing runtime UI translation: \(failure)") }
            print("Runtime UI keys: \(Set(keys).count); missing Japanese translations: \(failures.count)")
            if !failures.isEmpty { exit(1) }
        } catch {
            FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
            exit(1)
        }
    }
}
