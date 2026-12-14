import Testing
@testable import Perch

@Test func chatNavigationTracksIdentityWhenRecentChatsReorder() {
    let chats = [8, 3, 1, 7].map {
        Chat(id: Int64($0), guid: "sample-\($0)", identifier: "\($0)", groupName: nil, handles: [])
    }
    #expect(chats.adjacent(to: 3, by: 1)?.id == 1)
    let reordered = [chats[3]] + chats.dropLast()
    #expect(reordered.adjacent(to: 3, by: -1)?.id == 8)
    #expect(reordered.adjacent(to: 7, by: -1)?.id == 7)
    #expect(reordered.adjacent(to: 1, by: 1)?.id == 1)
    #expect(reordered.adjacent(to: nil, by: 1)?.id == 7)
    #expect([Chat]().adjacent(to: nil, by: 1) == nil)
}
