import Darwin
import FileAccess
import Foundation
import LeasedAccess
import Observation
import ScanCore
import TrashCore
import VolumeInfo

/// Taranacak konum hakkında, taramadan önce bilinmesi gerekenler
/// What has to be known about a location before it is scanned
public struct ScanTarget: Equatable, Sendable {
    /// Sembolik bağsız yol / The path free of symbolic links
    public let path: String
    /// Bulunduğu birim; okunamadıysa `nil` / The volume it is on; `nil` if unknown
    public let volume: VolumeLocation?
    /// `errno`; konum okunabildiyse `nil` / `errno`; `nil` if the location could be looked at
    public let failure: Int32?
    public let isFolder: Bool

    public init(path: String, volume: VolumeLocation?, failure: Int32? = nil, isFolder: Bool = true)
    {
        self.path = path
        self.volume = volume
        self.failure = failure
        self.isFolder = isFolder
    }

    /// Dosya sistemine sorar; ağ biriminde bekleyebilir
    /// Asks the file system; can wait on a network volume
    static func inspect(_ path: String) -> ScanTarget {
        let volume = Volumes.location(of: path)
        // Ağ birimine daha fazla dokunulmaz / A network volume is not touched any further
        if let volume, !volume.isLocal {
            return ScanTarget(path: path, volume: volume)
        }
        var status = stat()
        guard stat(path, &status) == 0 else {
            return ScanTarget(path: path, volume: volume, failure: errno)
        }
        var resolved = path
        if let found = realpath(path, nil) {
            resolved = String(cString: found)
            free(found)
        }
        return ScanTarget(
            path: resolved, volume: volume, isFolder: status.st_mode & S_IFMT == S_IFDIR)
    }

    /// Taramaya hiç başlamadan reddetme nedeni / Why it is refused before a scan starts
    var refusal: Problem? {
        if volume?.isLocal == false {
            return .networkVolume
        }
        if failure == ENOENT || failure == ENOTDIR {
            return .folderGone
        }
        // Öteki hataları tarayıcı bildirir / The scanner reports other errors
        if failure == nil, !isFolder {
            return .notAFolder
        }
        return nil
    }
}

/// Uygulamanın dış dünyayla temas noktaları; testler hepsini değiştirir
/// Where the app touches the outside world; tests replace all of it
public struct SessionEnvironment: Sendable {
    public var starter: any ScanStarting = TreeScanStarter()
    public var picker: any LocationAccess = OpenPanelLocationAccess()
    /// İkisi de dosya sistemine sorar; ana iş parçacığı dışında çağrılır
    /// Both ask the file system; they are called off the main thread
    public var inspect: @Sendable (String) -> ScanTarget = { ScanTarget.inspect($0) }
    public var listDisks: @Sendable () -> [Disk] = { Volumes.disks() }
    /// Bir birimin kökü taranırken disk rakamlarının ölçümü; ana iş parçacığı dışında çağrılır
    /// The measurement of the disk figures when the root of a volume is scanned; off the main
    /// thread
    public var measure: @Sendable (AccessLease) -> (any VolumeMeasuring)? = {
        VolumeMeasurement($0)
    }
    /// Bu süreyi aşan disk listesi beklenmez olur
    /// A disk listing older than this is no longer waited for
    public var listingTimeLimit: Duration = .seconds(10)
    public var introMemory = IntroMemory.userDefaults
    /// Beklemeden okunan bağlama tablosu / The mount table, read without waiting
    public var mountPoints: @Sendable () -> Set<String> = {
        Set(Volumes.mounted().map(\.mountPoint))
    }

    /// Uygulama açılırken bir kez kurduğunu verir. Verilmezse taşıma kapalıdır; böylece hiçbir
    /// test gerçek servisi kendiliğinden almaz.
    ///
    /// The app gives the one it creates at launch. Without it moving is off, so no test gets the
    /// real service by default.
    public var trash: (any TrashService)?
    /// Boşalacak alanın ölçümü / The measurement of the space to be freed
    public var measureFreed: TrashFlow.Measure = TrashFlow.measureOnDisk

    public init() {}
}

/// Uygulamanın tek penceresinin durumu: başlangıç, tarama, sonuç ya da bir hata. Dosya sistemine
/// soran her iş ana aktörün dışındadır.
///
/// The state of the app's one window: start, scanning, a result or a problem. Everything that
/// asks the file system is off the main actor.
@MainActor
@Observable
public final class SessionModel {
    public enum Screen {
        case start
        /// İlk bütün disk taramasından önceki açıklama; kira elde tutulur
        /// The explanation before the first scan of a whole disk; the lease is held
        case explainingAccess
        case scanning(ScanStatus)
        case browsing(BrowserModel)
        case problem(Problem)
    }

    /// Taranan ya da taranmış konum / The location being or having been scanned
    fileprivate struct Source {
        let lease: AccessLease
        /// Açma panelinden gelen konumda `nil`; ad yoldan alınır
        /// `nil` for a location from the panel; the name comes from the path
        let title: String?
        /// Konumun birimi; çıkarıldı mı diye bakmak için
        /// The volume of the location, to see whether it was ejected
        var mountPoint: String?
        var path: String?
    }

    public private(set) var screen: Screen = .start
    /// İzin rehberi penceresi açık mı. Çöp Sepeti penceresi açıkken açılmaz.
    /// Whether the access guide is shown. It does not open while the Trash sheet is up.
    public var isGuideShown: Bool {
        get { isGuideOpen }
        set { isGuideOpen = newValue && !trash.isActive }
    }
    private var isGuideOpen = false
    /// Açıklama başlangıç diski için görüldü mü; başlangıç ekranındaki bağlantı buna bakar. İzin
    /// verilip verilmediğini söylemez.
    /// Whether the explanation was seen for the start-up disk; the link of the start screen goes
    /// by it. It says nothing about whether access was given.
    public private(set) var isStartupAccessExplained: Bool
    public private(set) var disks: [Disk] = []
    /// Geri dönülebilecek sonuç, en çok bir tane: başlangıç ekranında, reddedilen bir seçimde ve
    /// açıklama ekranında. Yeni bir taramanın konumu kabul edilince, birimi ayrılınca ve uygulama
    /// kapanınca gider; yalnızca bellektedir.
    ///
    /// The result to go back to, one at most: on the start screen, after a refused choice and on
    /// the explanation. It goes when the location of a new scan is accepted, when its volume goes
    /// away and when the app quits; it is in memory only.
    public private(set) var keptResult: BrowserModel?
    /// Çöp Sepeti'ne taşıma; ekranların üstündedir, böylece disk çıkarılsa da sonuç kalır
    /// Moving to the Trash; above the screens, so that the result stays if the disk is ejected
    public let trash: TrashFlow

    @ObservationIgnored private let environment: SessionEnvironment
    @ObservationIgnored private var source: Source?
    @ObservationIgnored private var keptSource: Source?
    @ObservationIgnored private var scan: (any RunningScan)?
    /// Her yeni istekte artar; eski numaralı hiçbir sonuç uygulanmaz
    /// Rises with every new request; nothing with an old number is applied
    @ObservationIgnored private var attempt = 0
    private var isChoosing = false
    /// Son başlatılan ve son uygulanan disk listesinin numarası
    /// The numbers of the disk listing started last and of the one applied last
    @ObservationIgnored private var listing = 0
    @ObservationIgnored private var appliedListing = 0
    @ObservationIgnored private var listingsUnderWay = 0
    /// Beklenen listenin başladığı an / When the listing waited for started
    @ObservationIgnored private var listingSince: ContinuousClock.Instant?
    @ObservationIgnored private var wantsRefresh = false
    @ObservationIgnored private var retry: Task<Void, Never>?
    /// Kullanıcının her seçiminde ve geri dönüşünde artar; geç gelen bir bırakma buna bakar
    /// Rises whenever the user chooses or goes back; a late drop is checked against it
    @ObservationIgnored private var choices = 0
    /// Tarama biterken yerinde bulunamayan birim / The volume found missing as a scan ended
    @ObservationIgnored private var goneMountPoint: String?
    /// Testlerin beklediği süren iş / The work under way, which tests wait for
    @ObservationIgnored private(set) var work: Task<Void, Never>?

    public init(environment: SessionEnvironment = SessionEnvironment()) {
        self.environment = environment
        trash = TrashFlow(service: environment.trash, measure: environment.measureFreed)
        isStartupAccessExplained = environment.introMemory.wasShown(true)
    }

    public var canRescan: Bool {
        guard !trash.isActive else {
            return false
        }
        return switch screen {
        // Yeni bir seçime bakılırken görünen sonuç yeniden taranmaz
        // The result on screen is not rescanned while a new choice is being looked at
        case .browsing: keptResult == nil
        case .problem(let problem): problem.canRetry && source != nil
        case .start, .explainingAccess, .scanning: false
        }
    }

    /// Akış sürerken başka bir konum seçilmez ve ekrandan ayrılınmaz
    /// While a move is being asked for or made, no other location is chosen and the screen is not
    /// left
    public var canChooseLocation: Bool {
        !isScanning && !trash.isActive
    }

    /// Menü komutlarının uygulandığı sonuç; bir pencere açıkken ve tarama ekranında yoktur
    /// The result the menu commands act on; none while a sheet is up and off the result screen
    public var commandBrowser: BrowserModel? {
        guard case .browsing(let browser) = screen, !trash.isActive, !isGuideShown else {
            return nil
        }
        return browser
    }

    /// Uygulamayı kapatıp açmanın bedeli / What closing and reopening the app would cost
    public enum RestartCost: Equatable, Sendable {
        /// Çıkışın da reddedildiği durum: taşıma sürüyor ya da belirsiz bir sonuç açık
        /// Where quitting is refused too: a move runs, or an unclear result is open
        case refused
        /// Süren bir tarama yarıda kalır / A running scan is given up
        case losesRunningScan
        /// Ekrandaki ya da geri dönülebilen sonuç gider / The result on screen, or kept, goes
        case losesResult
        case nothing
    }

    public var restartCost: RestartCost {
        if trash.blocksQuit {
            return .refused
        }
        return switch screen {
        // Konuma henüz bakılıyorsa saklanan sonuç durur; kaybedilecek olan odur
        // While the location is still looked at, the kept result is there; it is what would go
        case .scanning: keptResult == nil ? .losesRunningScan : .losesResult
        case .browsing: .losesResult
        case .start, .explainingAccess, .problem: keptResult == nil ? .nothing : .losesResult
        }
    }

    // MARK: Çöp Sepeti / Trash

    /// Menü komutu ve ⌘⌫ açıksa `nil`. Grafikte klavye odağı varken oradaki öğe, yoksa seçim.
    /// `nil` while the menu command and ⌘⌫ are on. With the keyboard focus in a chart it is about
    /// the item marked there, otherwise about the selection.
    public var trashRefusal: TrashRefusal? {
        refusal { $0.commandRefusal }
    }

    /// Paneldeki düğme ve listenin menüsü açıksa `nil`
    /// `nil` while the button of the panel and the menu of the list are on
    public var selectionTrashRefusal: TrashRefusal? {
        refusal { $0.selectionRefusal }
    }

    /// Grafikteki bir öğenin menüsü ve VoiceOver eylemi açıksa `nil`
    /// `nil` while the menu and the VoiceOver action of a chart element are on
    public func trashRefusal(for target: ChartTarget) -> TrashRefusal? {
        refusal { $0.refusal(of: target) }
    }

    private func refusal(_ ofTree: (BrowserModel) -> TrashRefusal?) -> TrashRefusal? {
        guard case .browsing(let browser) = screen else {
            return .busy
        }
        if environment.trash == nil {
            return .notAvailable
        }
        if keptResult != nil || isChoosing || trash.isActive || isGuideShown {
            return .busy
        }
        return ofTree(browser)
    }

    /// Menü komutu ve ⌘⌫. Onay ister; hiçbir şey taşımaz.
    /// The menu command and ⌘⌫. Asks for a confirmation; moves nothing.
    public func requestTrash() {
        guard case .browsing(let browser) = screen else {
            return
        }
        if let target = browser.chartTarget {
            requestTrash(target)
        } else {
            requestSelectionTrash()
        }
    }

    /// Seçili öğeler için onay ister / Asks for a confirmation for the selected items
    public func requestSelectionTrash() {
        guard selectionTrashRefusal == nil, case .browsing(let browser) = screen, let source else {
            return
        }
        trash.review(browser.selectedItems, of: browser, lease: source.lease)
    }

    /// Grafikteki bir öğe için: önce öğe tek seçim olur, böylece listede ve panelde işaretli
    /// görünür, sonra yalnızca o incelenir. Başka hiçbir şeye dönülmez.
    ///
    /// For an item of a chart: it first becomes the only selection, so the list and panel show it
    /// marked, and then it alone is reviewed. There is no fallback to anything else.
    public func requestTrash(_ target: ChartTarget) {
        guard trashRefusal(for: target) == nil, case .browsing(let browser) = screen, let source,
            case .item(let node) = target.content
        else {
            return
        }
        browser.reveal(node)
        browser.aimChart(nil)
        guard browser.selection == .item(node), browser.selectedRows == [.item(node)] else {
            return
        }
        browser.focusList()
        trash.review([node], of: browser, lease: source.lease)
    }

    /// Sonuç ekranından, onaydan sonra yeni nedeni çıkan öğeleri yeniden inceler
    /// From the result: reviews again the items for which new reasons came up
    public func reviewTrashAgain() {
        guard case .finished(let result) = trash.phase, case .browsing(let browser) = screen,
            let source
        else {
            return
        }
        trash.dismiss()
        let nodes = result.toReviewAgain.filter {
            (browser.tree as? any RemovableTree)?.contains($0) ?? true
        }
        trash.review(nodes, of: browser, lease: source.lease)
    }

    /// Penceredeki "yeniden tara" ve "yeniden incele" iş görebilir mi: taranan konum hâlâ
    /// ekrandaysa. Disk çıkarıldıysa sonuç kapatılmadan durur.
    /// Whether "scan again" and "review again" in the sheet can do anything: with the scanned
    /// location still on screen. With the disk ejected, the result stays until it is closed.
    public var canFollowUpTrash: Bool {
        if case .browsing = screen, source != nil, keptResult == nil { true } else { false }
    }

    /// Onay ya da sonuç penceresinden yeni bir tarama / A new scan asked for from a sheet
    public func rescanAfterTrash() {
        guard canFollowUpTrash, !trash.isMoving else {
            return
        }
        trash.cancel()
        trash.dismiss()
        rescan()
    }

    public var isScanning: Bool {
        if case .scanning = screen {
            return true
        }
        return false
    }

    /// Bir seferde tek bir liste beklenir; bu sırada gelen istek ondan sonra yinelenir. Süre
    /// sınırını aşan liste beklenmez, yenisi başlatılır; eskisinin yanıtı yalnızca daha yeni bir
    /// liste uygulanmamışsa kullanılır. Yanıt vermeyen listeler en çok iki iş parçacığı tutar.
    ///
    /// One listing is waited for at a time; a request made meanwhile is run after it. A listing
    /// over the time limit is no longer waited for and another is started; the answer of the old
    /// one is used only if no newer list has been applied. Listings that do not answer hold two
    /// threads at most.
    public func refreshDisks() async {
        wantsRefresh = true
        let list = environment.listDisks
        while wantsRefresh, listingsUnderWay < 2, !isWaitingForListing {
            wantsRefresh = false
            listing += 1
            let number = listing
            listingSince = .now
            listingsUnderWay += 1
            let found = await offMain { list() }
            listingsUnderWay -= 1
            if number > appliedListing {
                appliedListing = number
                disks = found
            }
            if number == listing {
                listingSince = nil
            }
        }
        retryLater()
    }

    private var isWaitingForListing: Bool {
        listingSince.map { $0.duration(to: .now) < environment.listingTimeLimit } ?? false
    }

    /// Son istek beklenen listenin ardında kalmışsa, liste hiç dönmese de süre dolunca yinelenir
    /// A last request queued behind a listing is run when the time is up, even if the listing
    /// never returns
    private func retryLater() {
        guard wantsRefresh, listingsUnderWay < 2, isWaitingForListing, retry == nil else {
            return
        }
        let limit = environment.listingTimeLimit
        retry = Task { [weak self] in
            try? await Task.sleep(for: limit)
            guard let self else {
                return
            }
            retry = nil
            if wantsRefresh {
                await refreshDisks()
            }
        }
    }

    /// Yeni bir seçime bakılıyor ve eski sonuç hâlâ ekranda
    /// A new choice is being looked at and the result before it is still on screen
    public var isLookingAtChoice: Bool {
        if case .browsing = screen {
            return keptResult != nil
        }
        return false
    }

    /// Menüdeki "Sonuca Dön": sonucun görünmediği, dönülebildiği ekranlarda açıktır
    /// "Back to Result" of the menu: on where the result is off screen and can be returned to
    public var canReturnToResult: Bool {
        guard keptResult != nil, !trash.isActive else {
            return false
        }
        return switch screen {
        case .start, .explainingAccess, .problem: true
        case .scanning, .browsing: false
        }
    }

    // MARK: Konum seçme / Choosing a location

    public func chooseFolder() async {
        guard !isChoosing, canChooseLocation else {
            return
        }
        isChoosing = true
        defer { isChoosing = false }
        if let lease = await environment.picker.selectLocation() {
            open(lease, title: nil)
        }
    }

    public func scanDisk(_ disk: Disk) async {
        guard canChooseLocation else {
            return
        }
        let access = MountPointLocationAccess(mountPoint: disk.mountPoint)
        if let lease = await access.selectLocation() {
            open(lease, title: disk.name)
        }
    }

    /// Bırakılan öğe. Adresi geç gelebilir: bu arada geri dönüldüyse ya da yeni bir seçim
    /// yapıldıysa bırakma geçersizdir.
    ///
    /// A dropped item. Its address can arrive late: if the user went back or chose again in the
    /// meantime, the drop no longer counts.
    public func drop(_ access: any LocationAccess) async {
        choices += 1
        let number = choices
        guard let lease = await access.selectLocation() else {
            return
        }
        guard number == choices else {
            lease.release()
            return
        }
        open(lease, title: nil)
    }

    /// Yeni bir konumu tarar. Konum reddedilirse eldeki sonuç korunur. Süren bir tarama başka bir
    /// seçim için bırakılmaz: reddedilen bir bırakma onu yok ederdi. Önce iptal edilir.
    ///
    /// Scans a new location. If it is refused, the result at hand is kept. A running scan is not
    /// given up for another choice: a drop that is then refused would have destroyed it. It has
    /// to be cancelled first.
    public func open(_ lease: AccessLease, title: String?) {
        guard canChooseLocation else {
            lease.release()
            return
        }
        start(Source(lease: lease, title: title), isNewChoice: true)
    }

    public func rescan() {
        guard canRescan, let source else {
            return
        }
        start(source, isNewChoice: false)
    }

    /// Açıklama görüldü; bir daha kendiliğinden gösterilmez. Ayarlar açılınca da çağrılır:
    /// macOS uygulamayı kapatıp açtırabilir.
    /// The explanation was seen and is not shown by itself again. Also called when the settings
    /// are opened: macOS can have the app quit and reopened.
    public func markAccessExplained() {
        guard case .explainingAccess = screen else {
            return
        }
        rememberExplanation(isStartupDisk: source?.path == "/")
    }

    /// Rehber penceresinden Ayarlar açıldı: başlangıç diski için de görülmüş sayılır. Pencereyi
    /// yalnızca açıp kapatmak sayılmaz.
    /// The settings were opened from the guide sheet: that counts as seen for the start-up disk
    /// too. Only opening and closing the sheet does not.
    public func markGuideSettingsOpened() {
        rememberExplanation(isStartupDisk: true)
    }

    private func rememberExplanation(isStartupDisk: Bool) {
        environment.introMemory.markShown(isStartupDisk)
        if isStartupDisk {
            isStartupAccessExplained = true
        }
    }

    /// Açıklamadan taramaya geçer / Goes on from the explanation to the scan
    public func scanAfterExplanation() {
        guard case .explainingAccess = screen, let source else {
            return
        }
        markAccessExplained()
        start(source, isNewChoice: false)
    }

    /// İptal hemen başlangıca döner; yarım sonuç yoktur
    /// A cancel returns to the start at once; there is no partial result
    public func cancel() {
        if isScanning {
            backToStart()
        } else if isLookingAtChoice {
            // Yalnızca yeni seçim geri alınır; ekrandaki sonuç kalır
            // Only the new choice is taken back; the result on screen stays
            choices += 1
            stopWork()
            source?.lease.release()
            source = keptSource
            keptSource = nil
            keptResult = nil
        }
    }

    /// Başlangıca döner. Ekrandaki sonuç kirasıyla birlikte saklanır; zaten saklanan varsa o kalır.
    /// Goes to the start. The result on screen is kept with its lease; one kept already stays.
    public func backToStart() {
        guard !trash.isActive else {
            return
        }
        choices += 1
        stopWork()
        if case .browsing(let browser) = screen, keptResult == nil {
            keptResult = browser
            keptSource = source
        } else {
            source?.lease.release()
        }
        source = nil
        screen = .start
    }

    /// Saklanan sonuca yeniden taramadan döner / Returns to the kept result without a new scan
    public func backToResult() {
        guard !trash.isActive, let keptResult, let keptSource else {
            return
        }
        // Bakılmakta olan seçim de geri alınır / A choice still being looked at is taken back too
        choices += 1
        stopWork()
        source?.lease.release()
        source = keptSource
        screen = .browsing(keptResult)
        self.keptResult = nil
        self.keptSource = nil
    }

    /// Bir birim ayrıldı: taranan ya da taranmakta olan onun üzerindeyse ağaç bırakılır
    /// A volume went away: a tree or scan of something on it is dropped
    public func volumeDidUnmount(_ mountPoint: String) {
        volumeWentAway(mountPoint, saying: .diskEjected)
    }

    /// Adı değişen birimin bağlama noktası da değişir: ağaçtaki yollar artık yoktur
    /// A renamed volume gets a new mount point: the paths of the tree are gone
    public func volumeDidRename(from oldMountPoint: String) {
        // Tarama bildirimden önce bitip diski çıkarılmış sanmış olabilir
        // The scan may have ended before this notice and taken the disk for ejected
        if case .problem(.diskEjected) = screen, let goneMountPoint,
            URL(filePath: goneMountPoint).path == URL(filePath: oldMountPoint).path
        {
            screen = .problem(.diskRenamed)
        }
        volumeWentAway(oldMountPoint, saying: .diskRenamed)
    }

    private func volumeWentAway(_ mountPoint: String, saying problem: Problem) {
        if let keptSource, keptSource.isOn(mountPoint) {
            // Yeni seçime bakılırken hâlâ ekranda olabilir
            // It can still be on screen while a new choice is being looked at
            if case .browsing(let shown) = screen, shown === keptResult {
                screen = .scanning(ScanStatus(title: ""))
            }
            dropKeptResult()
        }
        guard let source, source.isOn(mountPoint) else {
            return
        }
        trash.abandon()
        stopWork()
        source.lease.release()
        self.source = nil
        screen = .problem(problem)
    }

    /// Yeniden denemenin işe yaramayacağı durumda kira hemen bırakılır
    /// Where trying again cannot help, the lease is let go of at once
    private func end(with problem: Problem) {
        if !problem.canRetry {
            source?.lease.release()
            source = nil
        }
        screen = .problem(problem)
    }

    // MARK: Tarama / Scanning

    private func stopWork() {
        attempt += 1
        goneMountPoint = nil
        scan?.cancel()
        scan = nil
        work?.cancel()
        work = nil
    }

    private var isOnStartScreen: Bool {
        if case .start = screen {
            return true
        }
        return false
    }

    private func dropKeptResult() {
        keptSource?.lease.release()
        keptSource = nil
        keptResult = nil
    }

    /// `isNewChoice`: yeni seçilen bir konum; yeniden tarama ya da açıklamadan devam değil.
    /// Saklanan sonuç burada bırakılmaz: `run()` konuma bakıp seçimi kabul edince bırakır.
    ///
    /// `isNewChoice`: a location just chosen; not a rescan, nor going on from the explanation.
    /// The kept result is not dropped here: `run()` does that once it has looked at the location
    /// and accepted it.
    private func start(_ new: Source, isNewChoice: Bool) {
        choices += 1
        stopWork()
        // Ret olursa dönülecek sonuç yalnızca yeni bir seçimde saklanır
        // A result to go back to is set aside for a new choice only
        // Önceki seçime hâlâ bakılıyorsa sonuç zaten saklıdır; `source` o seçimindir
        // If the choice before is still being looked at, the result is kept already, and
        // `source` is that choice's
        if isNewChoice, keptResult == nil, case .browsing(let browser) = screen {
            keptResult = browser
            keptSource = source
        } else if source?.lease !== new.lease {
            // Aynı kirayla yeniden tarama kirayı bırakmaz / A rescan keeps its own lease
            source?.lease.release()
        }
        source = new
        // Saklanan sonuç, bir ret ekranından seçilse de ekrana döner: bakıldığı orada söylenir ve
        // vazgeçilebilir. Başlangıçtan seçilince ve açıklamadan devam edilince ekrana gelmez: tarama
        // ekranının İptal düğmesi yeter.
        // A kept result comes back on screen, also for a choice made on a refusal: that is where
        // the look-up is told and can be taken back. Not for a choice made on the start screen, nor
        // on going on from the explanation: the scanning screen has its Cancel.
        if isNewChoice, let keptResult, !isOnStartScreen {
            screen = .browsing(keptResult)
        } else {
            screen = .scanning(ScanStatus(title: new.title ?? ""))
        }
        let number = attempt
        work = Task { [weak self] in
            await self?.run(new, attempt: number)
        }
    }

    private func run(_ new: Source, attempt number: Int) async {
        guard let url = try? new.lease.location() else {
            return
        }
        let path = url.path(percentEncoded: false)
        let inspect = environment.inspect
        let target = await offMain { inspect(path) }
        guard number == attempt else {
            return
        }
        if let refusal = target.refusal {
            new.lease.release()
            source = nil
            screen = .problem(refusal)
            return
        }
        let mountPoint = target.volume?.mountPoint
        source?.mountPoint = mountPoint
        source?.path = target.path
        let rootIsDisk = target.path == mountPoint
        // Açıklama sırasında önceki sonuç tutulur: geri dönülebilir
        // The earlier result is kept during the explanation: it can be returned to
        if rootIsDisk, !environment.introMemory.wasShown(target.path == "/") {
            screen = .explainingAccess
            return
        }
        // Seçim kabul edildi; önceki sonuç artık tutulmaz
        // The choice is accepted; the earlier result is let go of
        dropKeptResult()
        let title = title(of: new, at: target)
        screen = .scanning(ScanStatus(title: title))

        var measurement: (any VolumeMeasuring)?
        if rootIsDisk {
            // Kullanım taramadan önce okunur / The use is read before the scan
            let measure = environment.measure
            let lease = new.lease
            measurement = await offMain { measure(lease) }
            guard number == attempt else {
                return
            }
        }

        let result: Result<any TreeReading, ScanError>
        do throws(ScanError) {
            let running = try environment.starter.start(new.lease)
            scan = running
            let reader = Task { [weak self] in
                for await progress in running.progress {
                    self?.apply(progress, attempt: number, rootPath: target.path)
                }
            }
            defer { reader.cancel() }
            result = .success(try await running.tree())
        } catch {
            result = .failure(error)
        }
        guard number == attempt else {
            return
        }
        scan = nil

        let isEjected = mountPoint.map { !environment.mountPoints().contains($0) } ?? false
        goneMountPoint = isEjected ? mountPoint : nil
        switch result {
        case .failure(let error):
            guard let problem = Problem(error) else {
                return
            }
            end(with: isEjected ? .diskEjected : problem)
        case .success(let tree):
            if isEjected {
                end(with: .diskEjected)
                return
            }
            if case .scanning(var status) = screen {
                status.isFinishing = true
                screen = .scanning(status)
            }
            if let problem = Problem(emptyRootOf: tree) {
                end(with: problem)
                return
            }
            let unread = await offMain { UnreadFolders(in: tree) }
            guard number == attempt else {
                return
            }
            let browser = BrowserModel(
                tree: tree, rootName: title, rootIsDisk: rootIsDisk,
                unread: unread,
                viewOnly: disks.first { $0.mountPoint == mountPoint }?.viewOnly)
            screen = .browsing(browser)
            // Liste beklemez. Rakamlar bu ağacın göstericisine yazılır, başkasına gitmez.
            // The list does not wait. The figures go to the browser of this tree and no other.
            // Ölçüm bitene dek bu görev ağacı tutar: bu arada başka bir tarama yapılırsa, sonuç
            // bırakılmış olsa da eski ağaç o süre boyunca bellekte kalır.
            // This task holds the tree until the measurement ends: with another scan made
            // meanwhile, the old tree stays in memory that long, its result dropped or not.
            if let measurement {
                browser.diskUse = await offMain { measurement.diskUse(after: tree) }
            }
        }
    }

    private func apply(_ progress: ScanProgress, attempt number: Int, rootPath: String) {
        guard number == attempt, progress.scan == scan?.number, case .scanning(var status) = screen
        else {
            return
        }
        status.update(progress, rootPath: rootPath)
        screen = .scanning(status)
    }

    private func title(of source: Source, at target: ScanTarget) -> String {
        if let title = source.title {
            return title
        }
        if let disk = disks.first(where: { $0.mountPoint == target.path }) {
            return disk.name
        }
        let last = URL(filePath: target.path).lastPathComponent
        return last.isEmpty ? target.path : last
    }
}

extension SessionModel.Source {
    /// Konum bu bağlama noktasında ya da altında mı / Whether it is at or below this mount point
    fileprivate func isOn(_ unmounted: String) -> Bool {
        let base = unmounted.hasSuffix("/") ? String(unmounted.dropLast()) : unmounted
        // Başlangıç diski ayrılmaz / The start-up disk does not go away
        guard !base.isEmpty else {
            return false
        }
        if mountPoint == base {
            return true
        }
        return path == base || path?.hasPrefix(base + "/") == true
    }
}

/// Bekleyebilecek bir dosya sistemi sorusunu ortak havuzun dışında çalıştırır
/// Runs a question to the file system that may wait, off the shared pool
func offMain<Value: Sendable>(_ work: @escaping @Sendable () -> Value) async -> Value {
    await withCheckedContinuation { continuation in
        DispatchQueue.global(qos: .userInitiated).async {
            continuation.resume(returning: work())
        }
    }
}
