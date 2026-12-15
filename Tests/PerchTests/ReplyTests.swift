import Testing
@testable import Perch

@Test(arguments: [
    "Desired offset -3 is out of bounds",
    "Could not find message private-id",
    "replyTranscriptView not visible",
])
func missingReplyTargetSuggestsMessages(_ reason: String) {
    #expect(HiddenMessages.replyFailure(reason).sentence == "Couldn't open the original message. Reply in Messages.")
}

@Test(arguments: ["timed out waiting for sent messages", "unexpected error with private-id"])
func unconfirmedReplyWarnsBeforeRetry(_ reason: String) {
    #expect(HiddenMessages.replyFailure(reason).sentence == "Couldn't confirm your reply. Check Messages before retrying.")
}
