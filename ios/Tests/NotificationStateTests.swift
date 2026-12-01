import Foundation

@main struct NotificationStateTests {
    @MainActor static func main() async {
        // A full score before the fifth answer is still an unfinished quiz.
        var quiz = DemoData.snapshot().quiz!
        quiz.completed = true
        quiz.score = 5
        for i in quiz.questions.indices { quiz.questions[i].answer = nil }
        for i in 0..<4 {
            quiz.questions[i].answer = QuizAnswer(choiceIndex: 0, correct: true, answeredAt: "now")
        }
        precondition(!quiz.isFullyAnswered)
        quiz.questions[4].answer = QuizAnswer(choiceIndex: 3, correct: false, answeredAt: "now")
        quiz.score = 0
        precondition(quiz.isFullyAnswered, "Completion depends on all five answers, not score")

        var value = 1, writes: [Int] = []
        var completions: [NotificationBadgeQueue.Completion] = []
        let queue = NotificationBadgeQueue(timeout: .milliseconds(20)) { count, completion in
            writes.append(count)
            completions.append(completion)
        }
        queue.update { value }
        precondition(writes == [1], "Requesting a badge must return even if Apple never calls back")
        queue.update { value }
        precondition(writes == [1], "Coalesce an identical request already in flight")
        value = 0
        queue.update { value }
        precondition(writes == [1, 0], "Completion must request a clear immediately, despite a stuck pending-badge callback")
        completions[1]()
        completions[0]()
        await eventually { writes.count == 3 }
        precondition(writes == [1, 0, 0], "Reapply the clear if an old pending badge finishes late")
        completions[2]()
        await Task.yield()
        queue.update { nil }
        precondition(writes == [1, 0, 0], "Unknown state must preserve the incoming server badge")

        let beforeRetry = writes.count
        value = 1
        queue.update { value }
        // Deliberately never invoke this callback. The next refresh can retry.
        try? await Task.sleep(for: .milliseconds(60))
        queue.update { value }
        precondition(writes.count == beforeRetry + 2, "A missing callback must not stall future badge updates")
        print("PASS: all-five completion; nonblocking badge writes; immediate clear; late-callback correction; stalled-callback recovery")
    }

    @MainActor private static func eventually(_ condition: () -> Bool) async {
        let deadline = ContinuousClock.now.advanced(by: .seconds(1))
        while !condition() {
            precondition(ContinuousClock.now < deadline, "Timed out waiting for badge callback processing")
            await Task.yield()
        }
    }
}
