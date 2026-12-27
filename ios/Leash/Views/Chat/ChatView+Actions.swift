import SwiftUI

extension ChatView {
    func stopTurn() {
        model.cancel(store)
        stopTick += 1
    }

    func continueInterruptedTurn() {
        clearComposerError()
        let wasAtEnd = pinned && lastExactAtEnd
        withAnimation(Motion.layout) {
            model.continueTurn(store)
            pinned = true
        }
        followSend(wasAtEnd: wasAtEnd)
        sendTick += 1
    }

    func clearComposerError() {
        store.composerError = nil
    }
}
