/// Tarama sürerken VoiceOver'a ne zaman ne söyleneceği: başlarken bir kez, diskte her çeyrekte,
/// klasörde yarım dakikada bir ve sonuç hazırlanırken. Her ilerleme bildirimini okumak gevezelik
/// olurdu.
///
/// What VoiceOver is told during a scan, and when: once at the start, at each quarter of a disk,
/// every half minute for a folder, and while the result is put together. Reading out every
/// progress report would be chatter.
public struct ScanAnnouncements: Sendable {
    public enum Message: Equatable, Sendable {
        case started(title: String)
        case percent(Int)
        case found(items: Int)
        case finishing
    }

    /// İki duyuru arasındaki en az süre / The least time between two announcements
    static let pause = Duration.seconds(10)
    /// Yüzdesi olmayan taramada aralık / The interval of a scan without a percentage
    static let interval = Duration.seconds(30)

    private var last: ContinuousClock.Instant?
    private var quarter = 0
    private var isFinishingSaid = false

    public init() {}

    public mutating func next(
        _ status: ScanStatus, at now: ContinuousClock.Instant
    ) -> Message? {
        // Hazırlanırken ad henüz yoktur / There is no name yet while it is being prepared
        guard let last else {
            guard !status.title.isEmpty else {
                return nil
            }
            self.last = now
            return .started(title: status.title)
        }
        if status.isFinishing {
            guard !isFinishingSaid else {
                return nil
            }
            isFinishingSaid = true
            return .finishing
        }
        let passed = last.duration(to: now)
        if let fraction = status.fraction {
            let reached = Int(fraction * 4)
            guard reached > quarter, reached < 4, passed >= Self.pause else {
                return nil
            }
            quarter = reached
            self.last = now
            return .percent(reached * 25)
        }
        guard passed >= Self.interval else {
            return nil
        }
        self.last = now
        return .found(items: status.items)
    }
}
