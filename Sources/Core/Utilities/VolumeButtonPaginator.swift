import AVFoundation
import MediaPlayer
import UIKit

/// 用实体音量键翻页：监听系统音量变化，再悄悄把音量调回原位。
@MainActor
final class VolumeButtonPaginator {
    enum Button { case up, down }

    private let volumeView = MPVolumeView(frame: CGRect(x: -200, y: -200, width: 1, height: 1))
    private let session = AVAudioSession.sharedInstance()
    private var observation: NSKeyValueObservation?
    private var baseline: Float = 0.5
    private var ignoresChanges = false
    private let onPress: (Button) -> Void

    init(onPress: @escaping (Button) -> Void) { self.onPress = onPress }

    var isRunning: Bool { observation != nil }

    func start(in view: UIView) {
        guard observation == nil else { return }
        // `ambient` 不会打断用户正在播放的音乐。
        try? session.setCategory(.ambient, options: .mixWithOthers)
        try? session.setActive(true)
        // 视图必须在窗口里，系统才不弹出音量提示。
        volumeView.alpha = 0.001
        volumeView.isUserInteractionEnabled = false
        volumeView.accessibilityElementsHidden = true
        view.addSubview(volumeView)
        baseline = session.outputVolume
        // 顶到 0 或 100% 时再按同方向不会有变化，先留出余量。
        if baseline <= 0.05 || baseline >= 0.95 {
            baseline = baseline <= 0.05 ? 0.0625 : 0.9375
            setSystemVolume(baseline)
        }
        observation = session.observe(\.outputVolume, options: [.new]) { [weak self] _, change in
            guard let volume = change.newValue else { return }
            Task { @MainActor in self?.volumeChanged(to: volume) }
        }
    }

    func stop() {
        observation?.invalidate()
        observation = nil
        volumeView.removeFromSuperview()
    }

    private func volumeChanged(to volume: Float) {
        guard observation != nil, !ignoresChanges else { return }
        let difference = volume - baseline
        guard abs(difference) > 0.001 else { return }
        onPress(difference > 0 ? .up : .down)
        setSystemVolume(baseline)
    }

    private func setSystemVolume(_ volume: Float) {
        ignoresChanges = true
        Task { [weak self] in
            // MPVolumeView 的滑块要过一小会儿才可用。
            try? await Task.sleep(nanoseconds: 20_000_000)
            self?.volumeView.subviews.compactMap { $0 as? UISlider }.first?.setValue(volume, animated: false)
            try? await Task.sleep(nanoseconds: 60_000_000)
            self?.ignoresChanges = false
        }
    }
}
