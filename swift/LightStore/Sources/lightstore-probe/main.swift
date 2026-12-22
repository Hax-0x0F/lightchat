// lightstore-probe measures the store with invented messages (docs/findings/storage.md).
// Fill and open in separate runs, so that writing does not count in the footprint.
//
//   swift run -c release lightstore-probe fill DIR [MESSAGES]
//   swift run -c release lightstore-probe open DIR
import Darwin
import Foundation
import LightStore

func footprintMB() -> Double {
    var info = rusage_info_v4()
    let result = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
    }
    return result == 0 ? Double(info.ri_phys_footprint) / 1_048_576 : -1
}

func milliseconds(_ body: () async throws -> Void) async rethrows -> Double {
    let clock = ContinuousClock()
    let start = clock.now
    try await body()
    return (clock.now - start) / .milliseconds(1)
}

let arguments = CommandLine.arguments
guard arguments.count >= 3, ["fill", "open"].contains(arguments[1]) else {
    print("usage: lightstore-probe fill DIR [MESSAGES] | open DIR")
    exit(2)
}
let directory = URL(filePath: arguments[2], directoryHint: .isDirectory)
let account = "1"
// Not a secret: the probe's messages are invented.
let key = Data(repeating: 0x42, count: 32)
// The first chat holds half of the messages, as a long group chat would.
let longChat = "1000000000000000"
let chatIDs = [longChat] + (1..<100).map { "\(1_000_000_000_000_000 + $0)" }

if arguments[1] == "fill" {
    let count = arguments.count > 3 ? Int(arguments[3])! : 100_000
    let words = "an invented message about nothing with words of every usual length żółw".split(separator: " ")
    var random = SystemRandomNumberGenerator()
    let store = try await MessageStore.open(directory: directory, account: account, key: key)
    let time = try await milliseconds {
        for start in stride(from: 0, to: count, by: 500) {
            var batch: [StoredMessage] = []
            for number in start..<min(start + 500, count) {
                let text = (0..<Int.random(in: 1...25, using: &random)).map { _ in words.randomElement(using: &random)! }
                batch.append(StoredMessage(
                    id: String(format: "mid.$cAAAAinvented%020d", number),
                    chatID: number % 2 == 0 ? longChat : chatIDs[1 + number % 99],
                    senderID: "100000000000\(100 + number % 7)", text: text.joined(separator: " "),
                    timestamp: Date(timeIntervalSince1970: 1_600_000_000 + Double(number) * 60)))
            }
            try await store.save(batch)
        }
        try await store.saveChats(chatIDs.map { id in
            StoredChat(id: id, name: "Invented chat", kind: .group, encrypted: false, lastActivity: .now,
                       preview: StoredPreview(kind: .text, text: "invented"),
                       participants: (0..<5).map { StoredParticipant(id: "\($0)", name: "Invented person \($0)") })
        })
    }
    await store.close()
    print(String(format: "wrote %d messages in %.0f ms", count, time))
} else {
    let before = footprintMB()
    var opened: MessageStore?
    let open = try await milliseconds {
        opened = try await MessageStore.open(directory: directory, account: account, key: key)
    }
    let store = opened!
    var page: [StoredMessage] = []
    let first = try await milliseconds { page = try await store.messages(in: longChat, limit: 50) }
    let afterPage = footprintMB()
    let second = try await milliseconds { page = try await store.messages(in: longChat, before: page.last, limit: 50) }
    var chats = 0
    let list = try await milliseconds { chats = try await store.chats().count }
    var paged = 0
    let all = try await milliseconds {
        while !page.isEmpty {
            page = try await store.messages(in: longChat, before: page.last, limit: 50)
            paged += page.count
        }
    }
    print(String(format: "open %.1f ms, first page %.2f ms, next page %.2f ms, list of %d chats %.2f ms",
                 open, first, second, chats, list))
    print(String(format: "paged through %d more messages in %.0f ms", paged, all))
    print(String(format: "footprint: %.2f MB before, %.2f MB after one page, %.2f MB at the end",
                 before, afterPage, footprintMB()))
}
