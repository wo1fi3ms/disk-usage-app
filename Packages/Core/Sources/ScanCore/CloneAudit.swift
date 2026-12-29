// Yalnızca geliştirme derlemeleri / Development builds only
#if DEBUG
    import FileAccess
    import os

    /// Klonların açıklayabileceği fazlalığın sıkı sınırı: blok paylaşabilen dosyaların klon
    /// kimliği okunur ve aynı kimliği taşıyanlar bir kez sayılır. Bir inode bir kez hesaba
    /// girer, bu yüzden aynı dosyanın iki kez sayılması klon diye açıklanamaz. Kısmen
    /// değiştirilmiş klonların kimliği farklıdır; paylaştıkları bloklar da açıklanmamış kalır.
    ///
    /// The strict bound of what clones can explain: the clone ids of files that may share blocks
    /// are read and files with the same id count once. An inode enters once, so the same file
    /// counted twice cannot pass as a clone. A partly changed clone has its own id, so the
    /// blocks it still shares stay unexplained.
    struct CloneAudit {
        let scanner: TreeScanner

        private static let log = Logger(
            subsystem: "io.github.wo1fi3ms.disk-usage-app", category: "scan")

        /// Klonların açıklayamadığı fazlalık; varsa günlüğe yazılır
        /// The excess that clones do not explain; it is logged when there is any
        func unexplainedExcess(
            used: UInt64, counted: UInt64, lease: AccessLease
        ) throws(ScanError) -> UInt64 {
            guard counted > used else {
                return 0
            }
            let extra = Self.extraCopies(try scanner.walk(lease, details: .sharing).details)
            let excess = counted - used
            let unexplained = excess > extra ? excess - extra : 0
            if unexplained > 0 {
                scanner.didFindDoubleCount(unexplained)
                Self.log.error(
                    "Possible double count: \(unexplained, privacy: .public) bytes over")
            }
            return unexplained
        }

        /// Her klon kümesinde en büyük kopya dışındakilerin toplamı
        /// For each set of clones, the total of all copies but the largest
        static func extraCopies(_ files: [FileDetail]) -> UInt64 {
            struct Stream: Hashable {
                let device: Int32
                let cloneID: UInt64
            }
            var seen: Set<FileID> = []
            var streams: [Stream: (total: UInt64, largest: UInt64)] = [:]
            for file in files {
                guard let cloneID = file.cloneID, seen.insert(file.file).inserted else {
                    continue
                }
                let stream = Stream(device: file.file.device, cloneID: cloneID)
                let sum = streams[stream] ?? (0, 0)
                streams[stream] = (
                    saturatingSum(sum.total, file.allocated), max(sum.largest, file.allocated)
                )
            }
            return streams.values.reduce(0) { saturatingSum($0, $1.total - $1.largest) }
        }
    }
#endif
