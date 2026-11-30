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

        var value = 1, writes: [Int] = [], started = false
        var resume: CheckedContinuation<Void, Never>?
        let queue = NotificationBadgeQueue { count in
            if count == 1 {
                started = true
                await withCheckedContinuation { resume = $0 }
            }
            writes.append(count)
        }
        let first = Task { await queue.update { value } }
        while !started { await Task.yield() }
        value = 0
        let clear = Task { await queue.update { value } }
        resume?.resume()
        await first.value; await clear.value
        precondition(writes == [1, 0], "The final clear must finish after any older pending write")
        await queue.update { nil }
        precondition(writes == [1, 0], "Unknown state must preserve the incoming server badge")
        print("PASS: all-five completion and serialized, awaited badge clearing")
    }
}
