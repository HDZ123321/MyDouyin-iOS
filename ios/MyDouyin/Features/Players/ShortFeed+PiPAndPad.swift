import AVKit
import UIKit

/// Dedicated indirect scroll-wheel pan gesture so touch swipe delegates and tests
/// inspecting standard `UIPanGestureRecognizer` never confuse mouse-wheel paging with touch pans.
final class ShortFeedScrollWheelPanGestureRecognizer: UIPanGestureRecognizer {}

// MARK: - ShortFeed System PiP & Stage Manager Extensions

extension ShortFeedViewController {
    /// Toggles system-level Picture in Picture for the active short video or drama episode.
    @objc func handleKeyTogglePiP() {
        toggleCurrentShortPiP()
    }

    func toggleCurrentShortPiP() {
        guard let slotEngine = pool.engine(for: currentIndex) else {
            ToastPresenter.show("当前页面无可进入画中画的视频", in: self)
            return
        }
        slotEngine.allowsAutomaticPiP = true
        slotEngine.onRestoreFromPiP = { [weak self] completion in
            completion(self != nil)
        }
        if slotEngine.togglePictureInPicture() {
            let active = slotEngine.isPictureInPictureActive
            ToastPresenter.show(active ? "已退出系统画中画" : "已进入系统画中画，切出 App 可悬浮续播", in: self)
        } else {
            ToastPresenter.show("视频缓冲就绪后即可开启系统画中画", in: self)
        }
    }
}
