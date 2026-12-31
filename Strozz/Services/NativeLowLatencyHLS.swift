import AVFoundation
import Foundation
import OSLog

/// Delegate state is lock-protected; all playlist/index state lives on the origin actor.
final class NativeLowLatencyHLS: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
  static let scheme = "strozz-native-ll"
  let id = UUID()
  let sourceURL: URL
  let fixedRenditionID: String?
  let origin: NativeHLSOrigin
  private let lock = NSLock()
  private var tasks: [ObjectIdentifier: Task<Void, Never>] = [:]
  private var stopped = false
  let queue = DispatchQueue(label: "strozz.native-hls.requests")

  static var controlledAutoEnabled: Bool {
    #if DEBUG
    ProcessInfo.processInfo.environment["STROZZ_NATIVE_CONTROLLED_AUTO"] != "0"
    #else
    true
    #endif
  }

  init(sourceURL: URL, headers: [String: String], history: Double,
       masterPlaylist: String? = nil,
       controlledAuto: Bool = NativeLowLatencyHLS.controlledAutoEnabled,
       fixedRenditionID: String? = nil,
       initialBudget: NativeAdaptiveRenditionPolicy.Budget = .init(),
       loadData: NativeHLSOrigin.DataLoader? = nil,
       diagnostic: @escaping @Sendable (NativeHLSFailureDiagnostic) -> Void = { _ in },
       trace: (@Sendable (NativeHLSPlaybackDiagnostic) -> Void)? = nil,
       failure: @escaping @Sendable (NativeHLSError) -> Void) {
    self.sourceURL = sourceURL
    self.fixedRenditionID = fixedRenditionID
    origin = NativeHLSOrigin(root: sourceURL, headers: headers, history: history, loadData: loadData,
      masterPlaylist: masterPlaylist,
      controlledAuto: controlledAuto, fixedRenditionID: fixedRenditionID, initialBudget: initialBudget,
      diagnostic: diagnostic, trace: trace, failure: failure)
    super.init()
  }

  var assetURL: URL { URL(string: "\(Self.scheme)://\(id.uuidString)/root.m3u8")! }

  func resourceLoader(_ resourceLoader: AVAssetResourceLoader,
    shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest
  ) -> Bool {
    guard let url = request.request.url, url.scheme == Self.scheme else { return false }
    let key = ObjectIdentifier(request)
    lock.lock()
    guard !stopped else { lock.unlock(); request.finishLoading(with: URLError(.cancelled)); return true }
    let task = Task(executorPreference: origin.executor) { [weak self, origin] in
      do {
        let response = try await origin.response(url)
        guard !Task.isCancelled else { return }
        self?.queue.async { [weak self] in
          guard !request.isCancelled, !request.isFinished else { return }
          switch response {
          case .playlist(let data):
            request.contentInformationRequest?.contentType = "public.m3u-playlist"
            request.contentInformationRequest?.contentLength = Int64(data.count)
            request.contentInformationRequest?.isByteRangeAccessSupported = false
            if let body = request.dataRequest {
              let offset = max(body.requestedOffset, body.currentOffset)
              guard offset >= 0, offset <= data.count, body.requestedLength >= 0 else {
                request.finishLoading(with: NativeHLSError.invalidMedia); self?.remove(key); return
              }
              let end = body.requestsAllDataToEndOfResource ? data.count
                : Int(offset) + min(data.count - Int(offset), body.requestedLength)
              body.respond(with: data.subdata(in: Int(offset)..<end))
            }
          case .redirect(let url, let offset, let length):
            var next = URLRequest(url: url)
            next.setValue("bytes=\(offset)-\(offset + length - 1)", forHTTPHeaderField: "Range")
            request.redirect = next
            request.response = HTTPURLResponse(url: request.request.url!, statusCode: 302,
              httpVersion: "HTTP/1.1", headerFields: ["Location": url.absoluteString])
          }
          request.finishLoading()
          self?.remove(key)
        }
      } catch {
        guard !Task.isCancelled else { return }
        self?.queue.async { [weak self] in
          if !request.isCancelled, !request.isFinished { request.finishLoading(with: error) }
          self?.remove(key)
        }
      }
    }
    tasks[key] = task
    lock.unlock()
    return true
  }

  private func remove(_ key: ObjectIdentifier) {
    lock.lock(); tasks.removeValue(forKey: key); lock.unlock()
  }

  func resourceLoader(_ resourceLoader: AVAssetResourceLoader, didCancel request: AVAssetResourceLoadingRequest) {
    lock.lock(); let task = tasks.removeValue(forKey: ObjectIdentifier(request)); lock.unlock()
    task?.cancel()
  }

  func stop() {
    lock.lock()
    stopped = true
    let pending = Array(tasks.values)
    tasks.removeAll()
    lock.unlock()
    pending.forEach { $0.cancel() }
    Task(executorPreference: origin.executor) { [origin] in await origin.stop() }
  }
}

actor NativeHLSOrigin {
  nonisolated let executor: NativeHLSExecutor
  nonisolated var unownedExecutor: UnownedSerialExecutor { executor.asUnownedSerialExecutor() }

  typealias DataLoader = @Sendable (URLRequest) async throws -> (Data, URLResponse)
  typealias Snapshot = (parts: Int, renditions: Int, edgeAge: Double?, holdBack: Double?, hasPrefetch: Bool?,
    forwardBuffer: Double?, reportRefreshSeconds: Double?, reportRefreshMaxSeconds: Double?,
    inferredDiscontinuities: Int, cachedMediaBytes: Int)

  enum Response: Sendable {
    case playlist(Data)
    case redirect(URL, Int, Int)
  }
  struct Part: Sendable {
    let offset: Int
    let length: Int
    let duration: Double
    let independent: Bool
    var media: Data? = nil
    var timeline: [String: Double] = [:]
  }
  struct Segment: Sendable {
    let sequence: Int
    var url: URL
    let date: Date
    var initialization: URL?
    var initializationRange: Int? = nil
    var discontinuity: Int
    var periodReason: PeriodBoundary?
    let tags: [String]
    var parts: [Part] = []
    var complete = false
    var declaredDuration: Double?
    var hasTransportPredecessor = false
    var transportContinuation: NativeTransportStream.Continuation?
    var duration: Double { parts.isEmpty ? (declaredDuration ?? 0) : parts.reduce(0) { $0 + $1.duration } }
  }
  struct Rendition {
    let url: URL
    var segments: [Segment] = []
    var initialization: URL?
    var initializationLength: Int?
    var localMedia = false
    var target = 2
    var task: Task<Void, Never>?
    // Playlist probes must not keep unused media downloads alive.
    var lastMediaRequest = Date()
    var reachedLiveEdge = false
    var indexingPrefetch = false
    var nextURL: URL?
    var ended = false
    var hasPrefetch = true
    var publicationDuration: Double?
    var reportedCompleteSequence: Int?
    var reportedSegments: [Segment] = []
    var inferredDiscontinuities = 0
    var failure: NativeHLSError?
    var codecs: String?
    var bandwidth: Int?
    var resolution: String?

    var liveHoldBack: Double {
      // Cover the upstream publication interval plus the native part cushion.
      hasPrefetch ? 1.5 : (publicationDuration ?? Double(target)) + 1.5
    }

    var forwardBuffer: Double { hasPrefetch ? 3 : max(3, liveHoldBack) }

    var publishedSegments: [Segment] {
      guard !ended, let last = segments.lastIndex(where: { !$0.parts.isEmpty }) else { return segments }
      var published = Array(segments[...last])
      // Put the publication wait on the blocking playlist, not a media download.
      // The preload hint then names cached bytes, so a two-second upstream burst
      // cannot masquerade as a slow transfer of a 0.4-second part to AVPlayer ABR.
      published[last].parts.removeLast()
      published[last].complete = false
      published[last].declaredDuration = nil
      return published
    }
  }
  let root: URL
  let headers: [String: String]
  let history: Double
  let failure: @Sendable (NativeHLSError) -> Void
  let diagnostic: @Sendable (NativeHLSFailureDiagnostic) -> Void
  private let trace: (@Sendable (NativeHLSPlaybackDiagnostic) -> Void)?
  let session: URLSession
  private let loadData: DataLoader?
  private let resolvedMaster: String?
  private let variantNamespace = UUID().uuidString
  private var master: String?
  private var preparationTask: Task<Void, Error>?
  private(set) var advertisedTargetDuration: Int?
  private var advertisedPartHoldBack: Double?
  private var sources: [Int: Rendition] = [:]
  private var lastActive = 0
  private var stopped = false
  private var error: NativeHLSError?
  private var publishedParts = 0
  private var mediaServer: NativeHLSMediaServer?
  private var mediaBase: URL?
  private var cachedMediaBytes = 0
  private var reportsUpdatedAt = Date.distantPast
  private var reportTask: Task<Void, Never>?
  private var reportRefreshSeconds: TimeInterval?
  private var reportRefreshMaxSeconds: TimeInterval?
  private let controlledAuto: Bool
  private let fixedRenditionID: String?
  private var initialBudget: NativeAdaptiveRenditionPolicy.Budget
  private var controlled: NativeControlledHLSOrigin?
  private var inFlightRequests = 0
  private var requestDrainWaiters: [CheckedContinuation<Void, Never>] = []
  private static let manifestRetrySeconds: TimeInterval = 4
  private static let logger = Logger(subsystem: "com.thatcube.Strozz", category: "native-hls")
  #if DEBUG
  private var capturesRequests = false
  private var recentRequests: [[String: String]] = []
  private var traceRequests: [NativeHLSPlaybackDiagnostic] = []

  func enableRequestDiagnostics() async {
    capturesRequests = true
    await controlled?.enableRequestDiagnostics()
  }
  func requestDiagnostics() async -> [[String: String]] {
    if let controlled { return await controlled.requestDiagnostics() }
    return recentRequests
  }

  func timelineDiagnostics() async -> [[String: String]] {
    if let controlled { return await controlled.timelineDiagnostics() }
    return sources.sorted(by: { $0.key < $1.key }).flatMap { index, source in
      let segments = source.publishedSegments
      let sampled = Array(segments.prefix(2)) + Array(segments.dropFirst(2).suffix(4))
      return sampled.map { segment in
        ["rendition": String(index), "active": String(index == lastActive),
         "running": String(source.task != nil), "reached_live": String(source.reachedLiveEdge),
         "target_duration": String(advertisedTargetDuration ?? source.target),
         "upstream_target_duration": String(source.target),
         "last_media_request": String(source.lastMediaRequest.timeIntervalSince1970),
         "sequence": String(segment.sequence), "date": segment.date.ISO8601Format(),
         "duration": String(segment.duration), "period": String(segment.discontinuity),
         "format": segment.initialization == nil || segment.initializationRange != nil ? "ts" : "cmaf",
         "complete": String(segment.complete),
         "parts": segment.parts.map { String($0.duration) }.joined(separator: ","),
         "history_count": String(segments.count),
         "history_duration": String(segments.reduce(0) { $0 + $1.duration })]
      }
    }
  }

  private func recordConnection(_ values: [String: String], index: Int, sequence: Int) {
    guard capturesRequests else { return }
    recentRequests.append(values.merging([
      "path": "/connection/\(index)/\(sequence)", "end": Date().ISO8601Format(),
      "seconds": "0", "served": "true",
    ]) { _, next in next })
    if recentRequests.count > 512 { recentRequests.removeFirst(recentRequests.count - 512) }
  }

  private func recordRequest(_ path: String, started: Date, served: Bool, query: [URLQueryItem] = [],
                             bytes: Int? = nil) {
    if trace != nil {
      var counters = ["active_rendition": lastActive]
      counters["bytes"] = bytes
      for name in ["_HLS_msn", "_HLS_part"] {
        counters[name] = query.first(where: { $0.name == name })?.value.flatMap(Int.init)
      }
      traceRequests.append(.init(event: .request,
        attributes: ["path": path, "served": String(served)],
        metrics: ["duration_seconds": max(0, Date().timeIntervalSince(started)),
          "ended_uptime_seconds": ProcessInfo.processInfo.systemUptime], counters: counters))
      if traceRequests.count > 16 { traceRequests.removeFirst(traceRequests.count - 16) }
    }
    guard capturesRequests else { return }
    let fields = path.split(separator: "/")
    let index = path == "/root.m3u8" ? 0 : fields.dropFirst().first?.split(separator: ".").first.flatMap { Int($0) }
    let source = index.flatMap { sources[$0] }
    let tail = source?.publishedSegments.last
    var row = ["path": path, "start": started.ISO8601Format(), "end": Date().ISO8601Format(),
      "started_epoch": String(started.timeIntervalSince1970), "ended_epoch": String(Date().timeIntervalSince1970),
      "seconds": String(Date().timeIntervalSince(started)), "served": String(served),
      "last_active": String(lastActive)]
    if let bytes { row["bytes"] = String(bytes) }
    if let source { row["prefetch"] = String(source.indexingPrefetch) }
    if let tail {
      row["published_sequence"] = String(tail.sequence)
      row["published_parts"] = String(tail.parts.count)
      row["complete"] = String(tail.complete)
    }
    for name in ["_HLS_msn", "_HLS_part"] {
      if let value = query.first(where: { $0.name == name })?.value, Int(value) != nil { row[name] = value }
    }
    recentRequests.append(row)
    if recentRequests.count > 512 { recentRequests.removeFirst(recentRequests.count - 512) }
  }
  #endif

  init(root: URL, headers: [String: String], history: Double, loadData: DataLoader? = nil,
       masterPlaylist: String? = nil,
       controlledAuto: Bool = false, fixedRenditionID: String? = nil,
       initialBudget: NativeAdaptiveRenditionPolicy.Budget = .init(),
       diagnostic: @escaping @Sendable (NativeHLSFailureDiagnostic) -> Void = { _ in },
       trace: (@Sendable (NativeHLSPlaybackDiagnostic) -> Void)? = nil,
       failure: @escaping @Sendable (NativeHLSError) -> Void) {
    self.root = root; self.headers = headers; self.history = max(12, min(history, 1800))
    self.controlledAuto = controlledAuto
    self.fixedRenditionID = fixedRenditionID
    self.initialBudget = initialBudget
    self.failure = failure
    self.diagnostic = diagnostic
    self.trace = trace
    self.executor = NativeHLSExecutor(pipeline: "passthrough", trace: trace)
    self.loadData = loadData
    self.resolvedMaster = masterPlaylist
    let config = URLSessionConfiguration.ephemeral
    config.urlCache = nil
    config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
    config.timeoutIntervalForRequest = 8
    config.timeoutIntervalForResource = 12
    session = URLSession(configuration: config)
  }

  func stop() async {
    guard !stopped else { return }
    stopped = true
    traceState(reason: "stop")
    preparationTask?.cancel()
    preparationTask = nil
    await controlled?.stop()
    for source in sources.values { source.task?.cancel() }
    reportTask?.cancel()
    sources.removeAll()
    cachedMediaBytes = 0
    mediaServer?.stop()
    if inFlightRequests > 0 {
      await withCheckedContinuation { requestDrainWaiters.append($0) }
    }
    session.invalidateAndCancel()
  }

  func snapshot() async -> Snapshot {
    if let controlled { return await controlled.snapshot() }
    let source = sources[lastActive]
    let tail = source?.segments.last
    return (publishedParts, sources.count,
      tail.map { Date().timeIntervalSince($0.date.addingTimeInterval($0.duration)) },
      source?.liveHoldBack, source?.hasPrefetch, source?.forwardBuffer,
      reportRefreshSeconds, reportRefreshMaxSeconds, source?.inferredDiscontinuities ?? 0, cachedMediaBytes)
  }

  func liveTargetDate() async -> Date? {
    if let controlled { return await controlled.liveTargetDate() }
    return Self.liveTargetDate(in: sources, active: lastActive)
  }

  func liveEdgeDate() async -> Date? {
    if let controlled { return await controlled.liveEdgeDate() }
    return Self.liveEdgeDate(in: sources, active: lastActive)
  }

  func updateControlledPlayback(buffer: Double, budget: NativeAdaptiveRenditionPolicy.Budget) async throws -> Bool {
    initialBudget = budget
    guard let controlled else { return false }
    try await controlled.update(buffer: buffer, budget: budget)
    return true
  }

  static func liveTargetDate(in sources: [Int: Rendition], active: Int) -> Date? {
    guard let source = sources[active], let edge = liveEdgeDate(in: sources, active: active) else { return nil }
    return edge.addingTimeInterval(-source.liveHoldBack)
  }

  static func liveEdgeDate(in sources: [Int: Rendition], active: Int) -> Date? {
    // A faster inactive rendition is not evidence that the displayed rendition
    // is behind. Use the source whose media AVPlayer is actually requesting.
    guard let source = sources[active], source.reachedLiveEdge,
      let last = source.publishedSegments.last(where: { $0.duration > 0 }) else { return nil }
    return last.date.addingTimeInterval(last.duration)
  }

  func renderForTesting(_ segments: [Segment], ended: Bool = false,
                        hasPrefetch: Bool = true, target: Int = 2,
                        otherRenditions: [Int: Rendition] = [:], readyToServe: Bool = false) throws -> String {
    sources = otherRenditions
    sources[0] = Rendition(url: root, segments: segments)
    cachedMediaBytes = sources.values.reduce(0) { total, source in
      total + source.segments.reduce(0) { $0 + $1.parts.reduce(0) { $0 + ($1.media?.count ?? 0) } }
    }
    sources[0]?.ended = ended
    sources[0]?.hasPrefetch = hasPrefetch
    sources[0]?.target = target
    advertisedTargetDuration = sources.values.map(\.target).max()
    sources[0]?.publicationDuration = segments.filter(\.complete).map(\.duration).max()
    if readyToServe {
      master = ""
      sources[0]?.reachedLiveEdge = true
      sources[0]?.task = Task {}
    }
    return String(decoding: try playlist(0, base: URL(string: "\(NativeLowLatencyHLS.scheme)://test/root.m3u8")!), as: UTF8.self)
  }

  func media(_ path: String) async -> Data? {
    if let controlled { return await controlled.media(path) }
    #if DEBUG
    let started = Date()
    var servedBytes: Int?
    defer { recordRequest(path, started: started, served: servedBytes != nil, bytes: servedBytes) }
    #endif
    let fields = path.split(separator: "/")
    guard fields.count == 4, fields[0] == "part", let index = Int(fields[1]),
      let sequence = Int(fields[2]), let name = fields[3].split(separator: ".").first,
      let number = Int(name),
      number >= 0, sources[index] != nil else { return nil }
    sources[index]?.lastMediaRequest = Date()
    let deadline = Date().addingTimeInterval(4)
    while !stopped, error == nil, sources[index]?.failure == nil, !Task.isCancelled {
      if let segment = sources[index]?.segments.first(where: { $0.sequence == sequence }) {
        if segment.parts.indices.contains(number) {
          // A speculative preload is not proof that playback switched renditions.
          if segment.parts[number].media != nil {
            servedRendition(index, segment: segment, part: number, reason: "media_served")
          }
          #if DEBUG
          servedBytes = segment.parts[number].media?.count
          #endif
          return segment.parts[number].media
        }
        if segment.complete { return nil }
      }
      if Date() >= deadline { return nil }
      do { try await Task.sleep(for: .milliseconds(25)) } catch { return nil }
    }
    return nil
  }

  private func servedRendition(_ index: Int, segment: Segment, part: Int, reason: String) {
    let previous = lastActive
    lastActive = index
    if previous != index {
      traceMedia(.rendition, index: index, segment: segment, part: part, reason: reason, previous: previous)
      traceState(reason: "rendition_switch")
    }
  }

  private func request(_ url: URL) -> URLRequest {
    var request = URLRequest(url: url)
    headers.forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
    return request
  }

  private func data(_ url: URL, timeout: TimeInterval? = nil, media: Bool = false) async throws -> Data {
    try Task.checkCancellation()
    guard !stopped else { throw CancellationError() }
    inFlightRequests += 1
    defer {
      inFlightRequests -= 1
      if inFlightRequests == 0 {
        let waiters = requestDrainWaiters
        requestDrainWaiters.removeAll()
        waiters.forEach { $0.resume() }
      }
    }
    let data: Data
    let response: URLResponse
    var request = request(url)
    if let timeout { request.timeoutInterval = timeout }
    if let loadData { (data, response) = try await loadData(request) }
    else { (data, response) = try await session.data(for: request) }
    try Task.checkCancellation()
    guard !stopped else { throw CancellationError() }
    guard (response as? HTTPURLResponse)?.statusCode == 200 else {
      throw NativeHLSFailureDetail.httpStatus((response as? HTTPURLResponse)?.statusCode ?? -1)
    }
    guard data.count < (media ? 32 : 4) * 1024 * 1024 else { throw NativeHLSError.invalidMedia }
    return data
  }

  private func fail(_ error: Error, rendition: Int? = nil, operation: String = "playlist") {
    guard !stopped, !Task.isCancelled, self.error == nil, !(error is CancellationError),
      (error as? URLError)?.code != .cancelled else { return }
    if let rendition, sources[rendition]?.failure != nil { return }
    let reason = NativeHLSError.classify(error)
    let fatal = rendition == nil || rendition == lastActive
    let detail = NativeHLSFailureDiagnostic(error: error, operation: operation,
      rendition: rendition, active: lastActive, fatal: fatal)
    Self.logger.error("Native HLS failure: \(detail.attributes, privacy: .public) \(detail.metrics, privacy: .public) \(detail.counters, privacy: .public)")
    diagnostic(detail)
    if let rendition, var source = sources[rendition] {
      source.failure = reason
      source.reachedLiveEdge = false
      source.reportedCompleteSequence = nil
      cachedMediaBytes -= source.segments.reduce(0) { $0 + $1.parts.reduce(0) { $0 + ($1.media?.count ?? 0) } }
      source.segments = Self.retainedMetadata(source.segments, history: history)
      sources[rendition] = source
    }
    // Quarantine an unused quality for this engine. AVPlayer may reject that
    // switch, but its healthy rendition must keep downloading and playing.
    guard fatal else {
      if let rendition {
        sources[rendition]?.task?.cancel()
        sources[rendition]?.task = nil
      }
      return
    }
    self.error = reason
    sources.values.forEach { $0.task?.cancel() }
    failure(reason)
  }

  private func prepare() async throws {
    guard master == nil else { return }
    if let preparationTask { return try await preparationTask.value }
    let task = Task { [weak self] in
      guard let self else { throw CancellationError() }
      try await self.prepareMaster()
    }
    preparationTask = task
    defer { preparationTask = nil }
    try await task.value
  }

  private func prepareMaster() async throws {
    guard master == nil else { return }
    let text: String
    if let resolvedMaster { text = resolvedMaster }
    else { text = String(decoding: try await data(root), as: UTF8.self) }
    guard !stopped else { throw CancellationError() }
    guard master == nil else { return }
    if !text.contains("#EXT-X-STREAM-INF:") {
      guard fixedRenditionID == nil else { throw NativeHLSError.unsupported }
      sources[0] = Rendition(url: root)
      let manifest = try NativeCMAF.manifest(text, url: root)
      if controlledAuto, let entry = manifest.entries.last(where: { $0.duration != nil }),
        entry.initialization == nil, let duration = entry.duration, duration > 0 {
        let sample = try await data(entry.url, media: true)
        let bitrate = max(1, Int((Double(sample.count) * 8 / duration).rounded(.up)))
        controlled = NativeControlledHLSOrigin(variants: [
          .init(id: 0, url: root, bitrate: bitrate, manifest: manifest),
        ], headers: headers, history: history, target: manifest.targetDuration,
          namespace: variantNamespace, budget: initialBudget, loadData: loadData,
          diagnostic: diagnostic, trace: trace, failure: failure)
        #if DEBUG
        if capturesRequests { await controlled?.enableRequestDiagnostics() }
        #endif
      }
      master = ""
      return
    }
    var output: [String] = []
    var prepared: [Int: Rendition] = [:]
    var awaitingVariant = false
    var audioOnly = false
    var variantAttributes: [String: String] = [:]
    var fixedIndices: [Int] = []
    for line in text.components(separatedBy: .newlines) {
      if line.hasPrefix("#EXT-X-STREAM-INF:") {
        awaitingVariant = true
        audioOnly = NativeCMAF.isAudioOnlyVariant(line)
        variantAttributes = NativeCMAF.attributes(String(line.dropFirst("#EXT-X-STREAM-INF:".count)))
        if !audioOnly {
          if let identity = NativeCMAF.attributes(String(line.dropFirst("#EXT-X-STREAM-INF:".count)))["STABLE-VARIANT-ID"] {
            let attribute = "STABLE-VARIANT-ID=\"\(identity)\""
            guard !identity.isEmpty, let range = line.range(of: attribute) else { throw NativeHLSError.invalidMedia }
            // Twitch's quality labels must not alias another native asset's identity.
            output.append(line.replacingCharacters(in: range,
              with: "STABLE-VARIANT-ID=\"\(variantNamespace)-\(identity)\""))
          } else {
            output.append(line)
          }
        }
      }
      else if awaitingVariant, !line.isEmpty, !line.hasPrefix("#") {
        guard let url = URL(string: line, relativeTo: root)?.absoluteURL, url.scheme == "https",
          prepared.count < 16 else { throw NativeHLSError.unsupported }
        if !audioOnly {
          let index = prepared.count
          prepared[index] = Rendition(url: url)
          prepared[index]?.codecs = variantAttributes["CODECS"]
          prepared[index]?.bandwidth = variantAttributes["BANDWIDTH"].flatMap(Int.init)
          prepared[index]?.resolution = variantAttributes["RESOLUTION"]
          if NativeCMAF.renditionIdentity(variantAttributes) == fixedRenditionID {
            fixedIndices.append(index)
          }
          output.append("media/\(index).m3u8")
        }
        awaitingVariant = false
      } else { output.append(line) }
    }
    guard !prepared.isEmpty else { throw NativeHLSError.unsupported }
    if fixedRenditionID != nil {
      // IVS rotates even rendition hosts/paths on consecutive master fetches.
      guard fixedIndices.count == 1 else { throw NativeHLSError.unsupported }
      prepared = prepared.filter { $0.key == fixedIndices[0] }
      guard prepared.count == 1 else { throw NativeHLSError.unsupported }
    }
    // A multivariant HLS asset must advertise one stable target duration.
    // Discover it before exposing the master, not during an active switch.
    let manifests = try await withThrowingTaskGroup(of: (Int, NativeCMAF.Manifest).self) { group in
      for (index, source) in prepared {
        group.addTask {
          let text = String(decoding: try await self.data(source.url), as: UTF8.self)
          return (index, try NativeCMAF.manifest(text, url: source.url))
        }
      }
      var values: [Int: NativeCMAF.Manifest] = [:]
      for try await (index, manifest) in group { values[index] = manifest }
      return values
    }
    try Task.checkCancellation()
    guard !stopped else { throw CancellationError() }
    guard master == nil else { return }
    for (index, manifest) in manifests {
      prepared[index]?.target = manifest.targetDuration
      let metadata = Self.completedMetadata(manifest.entries)
      prepared[index]?.reportedSegments = Self.retainedMetadata(metadata, history: history)
      prepared[index]?.reportedCompleteSequence = metadata.last?.sequence
    }
    advertisedTargetDuration = manifests.values.map(\.targetDuration).max()
    sources = prepared
    reportsUpdatedAt = Date()
    let transportOnly = manifests.values.allSatisfy { $0.entries.allSatisfy { $0.initialization == nil } }
    if (controlledAuto && (prepared.count > 1 || transportOnly)) || fixedRenditionID != nil {
      let values = try prepared.sorted(by: { $0.key < $1.key }).map { index, source in
        guard let bitrate = source.bandwidth, let manifest = manifests[index] else { throw NativeHLSError.invalidMedia }
        return NativeControlledHLSOrigin.Variant(id: index, url: source.url, bitrate: bitrate, manifest: manifest)
      }
      controlled = NativeControlledHLSOrigin(variants: values, headers: headers, history: history,
        target: advertisedTargetDuration ?? 2, namespace: variantNamespace, budget: initialBudget,
        loadData: loadData, diagnostic: diagnostic, trace: trace, failure: failure)
      #if DEBUG
      if capturesRequests { await controlled?.enableRequestDiagnostics() }
      #endif
    }
    master = output.joined(separator: "\n")
  }

  private func updateRenditionReports() {
    guard sources.count > 1, reportTask == nil,
      Date().timeIntervalSince(reportsUpdatedAt) >= 1 else { return }
    let urls = sources.filter { $0.value.task == nil && $0.value.failure == nil }.mapValues(\.url)
    guard !urls.isEmpty else { return }
    // Reports help a later quality switch; an unused rendition must never hold
    // the active blocking playlist or compete with its already-indexed metadata.
    reportTask = Task(priority: .utility) { [weak self] in
      await self?.refreshRenditionReports(urls)
    }
  }

  private func refreshRenditionReports(_ urls: [Int: URL]) async {
    let start = ProcessInfo.processInfo.systemUptime
    defer {
      let duration = max(0, ProcessInfo.processInfo.systemUptime - start)
      reportRefreshSeconds = duration
      reportRefreshMaxSeconds = max(reportRefreshMaxSeconds ?? duration, duration)
      reportsUpdatedAt = Date()
      reportTask = nil
    }
    guard !stopped, !Task.isCancelled else { return }
    let reports = await withTaskGroup(of: (Int, [Segment]?).self) { group in
      for (index, url) in urls {
        group.addTask {
          do {
            let manifest = try NativeCMAF.manifest(
              String(decoding: await self.data(url), as: UTF8.self), url: url)
            return (index, Self.completedMetadata(manifest.entries))
          } catch {
            if !Task.isCancelled {
              Self.logger.warning("Rendition report refresh failed for variant \(index): \((error as NSError).code)")
            }
            return (index, nil)
          }
        }
      }
      var reports: [Int: [Segment]] = [:]
      for await (index, segments) in group { reports[index] = segments }
      return reports
    }
    guard !stopped, !Task.isCancelled else { return }
    for index in urls.keys {
      guard sources[index]?.failure == nil else { continue }
      sources[index]?.reportedCompleteSequence = reports[index]?.last?.sequence
      if let segments = reports[index], let source = sources[index] {
        sources[index]?.reportedSegments = Self.retainedMetadata(
          source.reportedSegments + source.segments + segments, history: history)
      }
    }
  }

  func response(_ url: URL) async throws -> Response {
    var requestedRendition: Int?
    #if DEBUG
    let started = Date()
    var served = false
    defer {
      recordRequest(url.path, started: started, served: served,
        query: URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [])
    }
    #endif
    do {
      try Task.checkCancellation()
      guard !stopped else { throw CancellationError() }
      try await prepare()
      guard !stopped else { throw CancellationError() }
      if let controlled { return try await controlled.response(url) }
      if let error { throw error }
      if url.path == "/root.m3u8", let master, !master.isEmpty {
        #if DEBUG
        served = true
        #endif
        return .playlist(Data(master.utf8))
      }
      let components = url.path.split(separator: "/").map(String.init)
      let index = url.path == "/root.m3u8" ? 0 : Int(components.dropFirst().first?.split(separator: ".").first ?? "")
      guard let index, sources[index] != nil else { throw NativeHLSError.invalidMedia }
      requestedRendition = index
      if let failure = sources[index]?.failure { throw failure }
      let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
      let msn = query.first { $0.name == "_HLS_msn" }?.value.flatMap(Int.init)
      let part = query.first { $0.name == "_HLS_part" }?.value.flatMap(Int.init)
      guard (msn == nil || msn! >= 0), (part == nil || (msn != nil && part! >= 0 && part! < 128))
      else { throw NativeHLSError.invalidMedia }
      if components.first != "part" {
        if sources[index]?.task == nil {
          sources[index]?.lastMediaRequest = Date()
          sources[index]?.reachedLiveEdge = false
          sources[index]?.task = Task(executorPreference: executor) { [weak self] in
            await self?.run(index, startingAt: msn)
          }
        }
        updateRenditionReports()
      }
      let deadline = Date().addingTimeInterval(components.first == "part" ? 4 : 12)
      while !stopped {
        try Task.checkCancellation()
        if let error { throw error }
        guard let source = sources[index] else { throw CancellationError() }
        if let failure = source.failure { throw failure }
        let published = source.publishedSegments
        if components.first == "part", components.count == 4,
          let sequence = Int(components[2]), let name = components[3].split(separator: ".").first,
          let number = Int(name),
          number >= 0, let segment = source.segments.first(where: { $0.sequence == sequence }),
          segment.parts.indices.contains(number) {
          let part = segment.parts[number]
          #if DEBUG
          served = true
          #endif
          servedRendition(index, segment: segment, part: number, reason: "resource_redirect")
          sources[index]?.lastMediaRequest = Date()
          return .redirect(segment.url, part.offset, part.length)
        }
        if components.first != "part",
          // A blocking reload identifies the client's playback position. Do not
          // hold its cached parts behind a cold rendition's catch-up to live.
          (source.reachedLiveEdge || msn != nil),
          published.contains(where: { !$0.parts.isEmpty }),
          published.filter(\.complete).reduce(0, { $0 + $1.duration }) >= Double((advertisedTargetDuration ?? source.target) * 3),
          let tail = published.last {
          let ready = source.ended || msn == nil || tail.sequence > msn! ||
            (tail.sequence == msn! && (part.map { tail.parts.count > $0 } ?? tail.complete))
          if ready || Date() >= deadline {
            let data = try playlist(index, base: url)
            #if DEBUG
            served = true
            #endif
            return .playlist(data)
          }
        }
        if Date() >= deadline {
          if components.first == "part" {
            throw URLError(.resourceUnavailable)
          }
          throw NativeHLSError.timeout
        }
        try await Task.sleep(for: .milliseconds(40))
      }
      throw CancellationError()
    } catch {
      if controlled != nil { throw error }
      if (error as? URLError)?.code != .resourceUnavailable {
        fail(error, rendition: requestedRendition)
      }
      throw error
    }
  }

  private func playlist(_ index: Int, base: URL) throws -> Data {
    guard let source = sources[index] else { throw NativeHLSError.unavailable }
    let published = source.publishedSegments
    guard let first = published.first, let last = published.last else { throw NativeHLSError.unavailable }
    // All renditions and reloads of this asset must advertise the same value.
    let holdBack = advertisedPartHoldBack ?? source.liveHoldBack
    let target = advertisedTargetDuration ?? source.target
    var lines = ["#EXTM3U", "#EXT-X-VERSION:9",
      "#EXT-X-TARGETDURATION:\(target)", "#EXT-X-MEDIA-SEQUENCE:\(first.sequence)",
      "#EXT-X-DISCONTINUITY-SEQUENCE:\(first.discontinuity)",
      "#EXT-X-PART-INF:PART-TARGET=0.45",
      "#EXT-X-SERVER-CONTROL:CAN-BLOCK-RELOAD=YES,PART-HOLD-BACK=\(holdBack)"]
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    var remaining = published.reduce(0) { $0 + $1.duration }
    var lastPeriod = first.discontinuity
    var lastInitialization: URL?
    for segment in published {
      if segment.discontinuity != lastPeriod {
        guard segment.discontinuity >= lastPeriod, segment.discontinuity - lastPeriod <= 16 else {
          throw NativeHLSError.invalidMedia
        }
        for _ in lastPeriod..<segment.discontinuity { lines.append("#EXT-X-DISCONTINUITY") }
        lastPeriod = segment.discontinuity
      }
      if let initialization = segment.initialization, lastInitialization != initialization {
        let range = segment.initializationRange.map { ",BYTERANGE=\"\($0)@0\"" } ?? ""
        lines.append("#EXT-X-MAP:URI=\"\(initialization.absoluteString)\"\(range)")
      }
      lastInitialization = segment.initialization
      lines.append(contentsOf: segment.tags)
      lines.append("#EXT-X-PROGRAM-DATE-TIME:\(formatter.string(from: segment.date))")
      if remaining <= Double(target * 3) {
        for (number, part) in segment.parts.enumerated() {
          let independent = part.independent ? ",INDEPENDENT=YES" : ""
          if source.localMedia, let mediaBase {
            let suffix = segment.initialization == nil || segment.initializationRange != nil ? "ts" : "mp4"
            lines.append("#EXT-X-PART:DURATION=\(String(format: "%.6f", part.duration)),URI=\"\(mediaBase.absoluteString)/part/\(index)/\(segment.sequence)/\(number).\(suffix)\"\(independent)")
          } else {
            lines.append("#EXT-X-PART:DURATION=\(String(format: "%.6f", part.duration)),URI=\"\(segment.url.absoluteString)\",BYTERANGE=\"\(part.length)@\(part.offset)\"\(independent)")
            }
        }
      }
      if segment.complete { lines += ["#EXTINF:\(String(format: "%.6f", segment.duration)),", segment.url.absoluteString] }
      remaining -= segment.duration
    }
    let sequence = last.complete ? last.sequence + 1 : last.sequence
    let number = last.complete ? 0 : last.parts.count
    let prefix = "\(NativeLowLatencyHLS.scheme)://\(base.host ?? "")"
    if source.ended {
      lines.append("#EXT-X-ENDLIST")
    } else if source.localMedia, let mediaBase {
      let suffix = source.initialization == nil ? "ts" : "mp4"
      lines.append("#EXT-X-PRELOAD-HINT:TYPE=PART,URI=\"\(mediaBase.absoluteString)/part/\(index)/\(sequence)/\(number).\(suffix)\"")
    } else if let next = source.nextURL, last.complete {
      lines.append("#EXT-X-PRELOAD-HINT:TYPE=PART,URI=\"\(next.absoluteString)\",BYTERANGE-START=0")
    } else if !last.complete, let part = last.parts.last {
      lines.append("#EXT-X-PRELOAD-HINT:TYPE=PART,URI=\"\(last.url.absoluteString)\",BYTERANGE-START=\(part.offset + part.length)")
    } else {
      lines.append("#EXT-X-PRELOAD-HINT:TYPE=PART,URI=\"\(prefix)/part/\(index)/\(sequence)/\(number).mp4\"")
    }
    for (otherID, other) in sources where otherID != index && other.failure == nil {
      if let tail = other.publishedSegments.last(where: { !$0.parts.isEmpty }), other.task != nil {
        lines.append("#EXT-X-RENDITION-REPORT:URI=\"\(otherID).m3u8\",LAST-MSN=\(tail.sequence),LAST-PART=\(tail.parts.count - 1)")
      } else if let sequence = other.reportedCompleteSequence {
        lines.append("#EXT-X-RENDITION-REPORT:URI=\"\(otherID).m3u8\",LAST-MSN=\(sequence),LAST-PART=0")
      }
    }
    advertisedPartHoldBack = holdBack
    return Data((lines.joined(separator: "\n") + "\n").utf8)
  }

  static func initialEntry(in entries: [NativeCMAF.Entry], requestedSequence: Int?) -> NativeCMAF.Entry? {
    let completed = entries.filter { $0.duration != nil && $0.date != nil }
    return completed.first(where: { $0.sequence == requestedSequence }) ?? completed.last
  }

  private static func completedMetadata(_ entries: [NativeCMAF.Entry], inferredDiscontinuities: Int = 0) -> [Segment] {
    entries.compactMap { entry in
      guard let date = entry.date, let duration = entry.duration else { return nil }
      return Segment(sequence: entry.sequence, url: entry.url, date: date,
        initialization: entry.initialization, discontinuity: entry.discontinuity + inferredDiscontinuities, tags: entry.tags,
        complete: true, declaredDuration: duration)
    }
  }

  static func retainedMetadata(_ segments: [Segment], history: Double) -> [Segment] {
    var bySequence: [Int: Segment] = [:]
    for segment in segments where segment.complete {
      var metadata = segment
      metadata.declaredDuration = segment.duration
      metadata.parts = []
      bySequence[segment.sequence] = metadata
    }
    var retained: [Segment] = []
    var duration = 0.0
    for segment in bySequence.values.sorted(by: { $0.sequence > $1.sequence }) {
      // HLS numbers consecutive EXTINF entries implicitly. Never bridge a
      // missed metadata window by presenting nonconsecutive source sequences.
      if let next = retained.last, segment.sequence != next.sequence - 1 { break }
      if retained.count >= 6 && (duration >= history || retained.count >= 1000) { break }
      retained.append(segment)
      duration += segment.duration
    }
    return Array(retained.reversed())
  }

  func upstreamManifest(_ index: Int) async throws -> NativeCMAF.Manifest {
    guard let url = sources[index]?.url else { throw CancellationError() }
    let bytes: Data
    do {
      bytes = try await data(url)
    } catch {
      try Task.checkCancellation()
      guard !stopped, index == lastActive,
        sources[index]?.segments.contains(where: { !$0.parts.isEmpty }) == true,
        let network = error as? URLError,
        network.code == .timedOut || network.code == .networkConnectionLost else { throw error }
      Self.logger.warning("Retrying active manifest in place: rendition \(index), code \(network.code.rawValue)")
      diagnostic(.init(error: error, operation: "manifest_retry", rendition: index,
        active: lastActive, fatal: false))
      // Bound the whole retry, not just URLSession's inactivity timeout.
      bytes = try await withThrowingTaskGroup(of: Data.self) { group in
        group.addTask { try await self.data(url, timeout: Self.manifestRetrySeconds) }
        group.addTask {
          try await Task.sleep(for: .seconds(Self.manifestRetrySeconds))
          throw URLError(.timedOut)
        }
        defer { group.cancelAll() }
        guard let result = try await group.next() else { throw CancellationError() }
        return result
      }
    }
    return try NativeCMAF.manifest(String(decoding: bytes, as: UTF8.self), url: url)
  }

  private func transportAnchor(in entries: [NativeCMAF.Entry],
                               at entry: NativeCMAF.Entry) async throws -> NativeCMAF.Entry {
    guard entry.initialization == nil else { return entry }
    let candidates = entries.filter {
      $0.sequence <= entry.sequence && $0.discontinuity == entry.discontinuity
    }.suffix(6)
    var expected = entry.sequence
    for candidate in candidates.reversed() {
      guard candidate.sequence == expected else { throw NativeHLSError.transition }
      let bytes = try await data(candidate.url, media: true)
      guard !bytes.isEmpty, bytes.count <= 32 * 1024 * 1024, bytes.count.isMultiple(of: 188) else {
        throw NativeHLSError.invalidMedia
      }
      var transport = NativeTransportStream()
      do {
        for offset in stride(from: 0, to: bytes.count, by: 188) {
          _ = try transport.append(bytes.subdata(in: offset..<offset + 188))
        }
        _ = try transport.finish(expectedDuration: candidate.duration)
        return candidate
      } catch NativeHLSError.transportKeyframe {
        expected -= 1
      }
    }
    throw NativeHLSError.transportKeyframe
  }

  private func run(_ index: Int, startingAt requestedSequence: Int? = nil) async {
    let reader = NativeHLSChunkReader()
    defer { reader.stop() }
    var operation = "manifest"
    do {
      guard sources[index] != nil else { return }
      var next: Int? = sources[index]?.segments.last.map { $0.sequence + 1 }
      if let requestedSequence, let cachedNext = next, requestedSequence > cachedNext {
        // A retired rendition must resume at the client's position, not put
        // obsolete media downloads ahead of its blocking reload.
        next = nil
      }
      var map: URL?
      var mapData: Data?
      var disc: Int?
      var track: NativeCMAF.Track?
      var endClock: Double?
      while !stopped {
        try Task.checkCancellation()
        if index != lastActive, let last = sources[index]?.lastMediaRequest, Date().timeIntervalSince(last) > 8 { break }
        operation = "manifest"
        let manifest = try await upstreamManifest(index)
        sources[index]?.hasPrefetch = manifest.hasPrefetch
        sources[index]?.publicationDuration = manifest.entries.compactMap(\.duration).max()
        if next == nil {
          let completed = manifest.entries.filter { $0.duration != nil && $0.date != nil }
          guard let selected = Self.initialEntry(in: completed, requestedSequence: requestedSequence)
          else { throw NativeHLSError.unsupported }
          let first = try await transportAnchor(in: completed, at: selected)
          // Keep the timeline prefix seen before this rendition was selected.
          // Starting its playlist at a newer upstream window rebases AVPlayer's
          // time mapping during an adaptive switch, even as new parts arrive.
          let metadata = Self.retainedMetadata(
            ((sources[index]?.reportedSegments ?? [])
              + Self.completedMetadata(completed, inferredDiscontinuities: sources[index]?.inferredDiscontinuities ?? 0)
              + (sources[index]?.segments ?? [])).filter { $0.sequence < first.sequence }, history: history)
          if let segments = sources[index]?.segments {
            cachedMediaBytes -= segments.reduce(0) { $0 + $1.parts.reduce(0) { $0 + ($1.media?.count ?? 0) } }
          }
          sources[index]?.segments = metadata
          next = first.sequence
        }
        guard let expected = next, let first = manifest.entries.first else { throw NativeHLSError.invalidMedia }
        if first.sequence > expected {
          if let source = sources[index] {
            sources[index]?.reportedSegments = Self.retainedMetadata(
              source.reportedSegments + source.segments, history: history)
          }
          if let segments = sources[index]?.segments {
            cachedMediaBytes -= segments.reduce(0) { $0 + $1.parts.reduce(0) { $0 + ($1.media?.count ?? 0) } }
          }
          sources[index]?.segments.removeAll()
          sources[index]?.reachedLiveEdge = false
          next = nil
          continue
        }
        guard let entry = manifest.entries.first(where: { $0.sequence == expected }) else {
          if manifest.ended {
            sources[index]?.ended = true
            sources[index]?.task = nil
            return
          }
          try await Task.sleep(for: .milliseconds(120)); continue
        }
        let previous = sources[index]?.segments.last
        let previousMapData = mapData
        if disc != entry.discontinuity || map != entry.initialization {
          if let initialization = entry.initialization {
            operation = "initialization"
            let bytes = try await data(initialization)
            track = try NativeCMAF.videoTrack(bytes)
            mapData = bytes
          } else {
            track = nil
            mapData = nil
          }
          if disc != entry.discontinuity || previous?.initialization != map { endClock = nil }
          map = entry.initialization
          disc = entry.discontinuity
          sources[index]?.initialization = map
          sources[index]?.target = manifest.targetDuration
          sources[index]?.localMedia = true
          if mediaServer == nil {
            let server = try NativeHLSMediaServer(executor: executor) { [weak self] path in
              await self?.media(path)
            }
            mediaServer = server
            mediaBase = try await server.start()
          }
        }
        sources[index]?.nextURL = manifest.entries.first(where: { $0.sequence == expected + 1 })?.url
        let date = entry.date ?? previous.map { $0.date.addingTimeInterval($0.duration) }
        guard let date else { throw NativeHLSError.invalidMedia }
        var period = entry.discontinuity + (sources[index]?.inferredDiscontinuities ?? 0)
        let boundary = Self.periodBoundary(previous: previous, entry: entry, date: date, period: period,
          previousMap: endClock == nil ? nil : previousMapData, currentMap: mapData)
        if boundary?.inferred == true {
          sources[index]?.inferredDiscontinuities += 1
          period += 1
        }
        if boundary != nil { endClock = nil }
        let predecessor = previous.flatMap {
          $0.sequence + 1 == entry.sequence && $0.discontinuity == period && $0.complete
            ? $0.transportContinuation : nil
        }
        sources[index]?.segments.append(Segment(sequence: entry.sequence, url: entry.url, date: date,
          initialization: entry.initialization, discontinuity: period, periodReason: boundary, tags: entry.tags,
          hasTransportPredecessor: predecessor != nil))
        let emitTrace = trace
        let transfer: @Sendable (NativeHLSPlaybackDiagnostic) -> Void = { detail in
          emitTrace?(.init(event: detail.event,
            attributes: detail.attributes.merging(["pipeline": "passthrough"]) { _, new in new },
            metrics: detail.metrics,
            counters: detail.counters.merging(["rendition": index, "sequence": entry.sequence]) { _, new in new }))
        }
        let deliveryStartedAt = ProcessInfo.processInfo.systemUptime
        #if DEBUG
        let observeMetrics: @Sendable ([String: String]) -> Void = { [weak self] values in
          Task { await self?.recordConnection(values, index: index, sequence: entry.sequence) }
        }
        let readStarted = Date()
        var readCompleted = false
        defer {
          recordRequest("/upstream/\(index)/\(entry.sequence)", started: readStarted, served: readCompleted)
        }
        #else
        let observeMetrics: (@Sendable ([String: String]) -> Void)? = nil
        #endif
        sources[index]?.indexingPrefetch = entry.duration == nil
          || (!manifest.hasPrefetch && entry.sequence == manifest.entries.last?.sequence)
        var buffer = Data()
        var offset = 0
        var fragmentOffset = 0
        var timing: NativeCMAF.Timing?
        var partOffset = 0
        var partTicks: UInt64 = 0
        var partDuration = 0.0
        var cmafStart: Double?
        var independent = false
        var transportStream = NativeTransportStream(capturesDiagnostics: trace != nil, continuing: predecessor)
        var tsPending = Data()
        var tsInitialization = Data()
        var cmafPending = Data()
        var deliveryTiming = NativeHLSChunkReader.DeliveryTiming(startedAt: deliveryStartedAt)
        var bodyComplete = false
        defer {
          if deliveryTiming.chunks > 0 {
            emitTrace?(.init(event: .delivery,
              attributes: ["pipeline": "passthrough", "stage": "ingress_index",
                "body_complete": String(bodyComplete)],
              metrics: deliveryTiming.metrics,
              counters: ["rendition": index, "sequence": entry.sequence,
                "ingress_chunks": deliveryTiming.chunks, "ingress_bytes": deliveryTiming.bytes]))
          }
        }
        operation = "media"
        let finalURL = try await reader.readSegment(request(entry.url),
          incrementalCMAF: track != nil && entry.duration == nil,
          completedURL: {
            guard let playlist = await self.sources[index]?.url else { throw CancellationError() }
            return try await entry.completedURL(in: self.data(playlist, timeout: 1), playlist: playlist)
          },
          observeMetrics: observeMetrics, observeTransfer: transfer) { bytes, receivedAt in
          let consumedAt = ProcessInfo.processInfo.systemUptime
          let processing = emitTrace.map { _ in NativeHLSChunkReader.ProcessingTiming() }
          var completed = false
          defer {
            deliveryTiming.observe(bytes: bytes.count, receivedAt: receivedAt,
              consumedAt: consumedAt, finishedAt: ProcessInfo.processInfo.systemUptime)
            let detail = processing?.finish(pipeline: "passthrough", stage: "index_chunk",
              completed: completed,
              counters: ["rendition": index, "sequence": entry.sequence, "input_bytes": bytes.count])
            if let detail { emitTrace?(detail) }
          }
          try Task.checkCancellation()
          operation = "indexing"
          buffer.append(bytes)
          guard buffer.count < 32 * 1024 * 1024 else { throw NativeHLSError.invalidMedia }
          while !buffer.isEmpty {
            if track == nil {
              guard buffer.count >= 188 else { break }
              let packet = Data(buffer.prefix(188))
              buffer.removeFirst(188)
              tsPending.append(packet)
              if let range = try transportStream.append(packet) {
                if tsInitialization.isEmpty {
                  tsInitialization = Data(tsPending.prefix(transportStream.initializationLength))
                  if var source = sources[index], let last = source.segments.indices.last,
                    last > 0, source.segments[last - 1].initialization != nil {
                    source.segments[last].initialization = entry.url
                    source.segments[last].initializationRange = transportStream.initializationLength
                    sources[index] = source
                  }
                }
                var bytes = Data(tsPending.prefix(range.length))
                if range.offset != 0 { bytes = tsInitialization + bytes }
                try publish(index, Part(offset: range.offset, length: range.length,
                                        duration: range.duration, independent: range.independent,
                                        media: bytes, timeline: range.timeline))
                tsPending.removeFirst(range.length)
              }
              continue
            }
            guard buffer.count >= 8 else { break }
            let length = try NativeCMAF.integer(buffer, 0)
            guard length == 1 || (length >= 8 && length <= 32 * 1024 * 1024) else { throw NativeHLSError.invalidMedia }
            if length == 1, buffer.count < 16 { break }
            let size = length == 1 ? try NativeCMAF.integer(buffer, 8, 8) : length
            guard size >= (length == 1 ? 16 : 8), size <= 32 * 1024 * 1024 else { throw NativeHLSError.invalidMedia }
            let boxLength = Int(size)
            guard buffer.count >= boxLength else { break }
            let boxData = Data(buffer.prefix(boxLength))
            buffer.removeFirst(boxLength)
          guard let box = try NativeCMAF.boxes(boxData).first else { throw NativeHLSError.invalidMedia }
          if box.type == "moof" {
            guard timing == nil else { throw NativeHLSError.invalidMedia }
            guard let track else { throw NativeHLSError.invalidMedia }
            let nextTiming = try NativeCMAF.timing(box.payload, track: track)
            if try NativeCMAF.shouldFlushPart(accumulated: partTicks, next: nextTiming.durationTicks,
                                            scale: track.scale) {
              try publish(index, Part(offset: partOffset, length: offset - partOffset,
                                      duration: partDuration, independent: independent, media: cmafPending,
                                      timeline: cmafTimeline(start: cmafStart, track: track)))
              cmafPending.removeAll(keepingCapacity: true)
              partTicks = 0
              partDuration = 0
            }
            timing = nextTiming
            fragmentOffset = offset
            cmafPending.append(boxData)
          } else if box.type == "mdat" {
            cmafPending.append(boxData)
            guard let frame = timing, let track else { throw NativeHLSError.invalidMedia }
            if let endClock, abs(frame.start - endClock) > 0.002 {
              guard partDuration == 0, var source = sources[index], let last = source.segments.indices.last,
                source.segments[last].parts.isEmpty, frame.independent else { throw NativeHLSError.transition }
              source.inferredDiscontinuities += 1
              source.segments[last].discontinuity += 1
              source.segments[last].periodReason = .decodeClockGap
              sources[index] = source
            }
            endClock = frame.start + frame.duration
            if partDuration == 0 {
              partOffset = fragmentOffset
              independent = frame.independent
              cmafStart = frame.start
            }
            partTicks += frame.durationTicks
            partDuration = Double(partTicks) / Double(track.scale)
            let bounds = try NativeCMAF.partTickBounds(scale: track.scale)
            guard partTicks <= bounds.maximum else { throw NativeHLSError.unsupported }
            if partTicks >= bounds.minimum {
              try publish(index, Part(offset: partOffset, length: offset + boxLength - partOffset,
                                      duration: partDuration, independent: independent, media: cmafPending,
                                      timeline: cmafTimeline(start: cmafStart, track: track)))
              cmafPending.removeAll(keepingCapacity: true)
              partTicks = 0
              partDuration = 0
            }
            timing = nil
          } else if box.type == "skip" {
            guard timing == nil else { throw NativeHLSError.unsupported }
          } else if !["emsg", "styp", "sidx", "free", "prft"].contains(box.type) { throw NativeHLSError.unsupported }
          offset += boxLength
          }
          operation = "media"
          completed = true
        }
        bodyComplete = true
        let finalization = emitTrace.map { _ in NativeHLSChunkReader.ProcessingTiming() }
        var finalized = false
        defer {
          if let detail = finalization?.finish(pipeline: "passthrough", stage: "segment_finalize",
            completed: finalized, counters: ["rendition": index, "sequence": entry.sequence]) { emitTrace?(detail) }
        }
        operation = "indexing"
        guard buffer.isEmpty, timing == nil else { throw NativeHLSError.invalidMedia }
        if track == nil {
          let range = try transportStream.finish(expectedDuration: entry.duration)
          let bytes = range.offset == 0 ? tsPending : tsInitialization + tsPending
          try publish(index, Part(offset: range.offset, length: range.length,
                                  duration: range.duration, independent: range.independent,
                                  media: bytes, timeline: range.timeline))
        }
        if partDuration > 0 {
          try publish(index, Part(offset: partOffset, length: offset - partOffset,
            duration: partDuration, independent: independent, media: cmafPending,
            timeline: cmafTimeline(start: cmafStart, track: track)))
        }
        if var source = sources[index], !source.segments.isEmpty {
          let last = source.segments.count - 1
          if let finalURL { source.segments[last].url = finalURL }
          source.segments[last].complete = true
          source.segments[last].transportContinuation = transportStream.continuation
          let duration = source.segments[last].duration
          guard duration > 0, duration.rounded() <= Double(advertisedTargetDuration ?? source.target)
          else { throw NativeHLSError.unsupported }
          var retained = source.segments.reduce(0) { $0 + $1.duration }
          while source.segments.count > 6 && (retained > history || source.segments.count > 1000) {
            let removed = source.segments.removeFirst()
            retained -= removed.duration
            cachedMediaBytes -= removed.parts.reduce(0) { $0 + ($1.media?.count ?? 0) }
          }
          var age = 0.0
          for i in source.segments.indices.reversed() {
            if age > Double((advertisedTargetDuration ?? source.target) * 3 + 8) {
              for p in source.segments[i].parts.indices {
                cachedMediaBytes -= source.segments[i].parts[p].media?.count ?? 0
                source.segments[i].parts[p].media = nil
                source.segments[i].parts[p].timeline.removeAll()
              }
            }
            age += source.segments[i].duration
          }
          sources[index] = source
        }
        finalized = true
        next = expected + 1
        #if DEBUG
        readCompleted = true
        #endif
      }
      sources[index]?.task = nil
    } catch {
      sources[index]?.task = nil
      fail(error, rendition: index, operation: operation)
    }
  }

  private func cmafTimeline(start: Double?, track: NativeCMAF.Track?) -> [String: Double] {
    guard trace != nil else { return [:] }
    var timeline: [String: Double] = [:]
    timeline["video_decode_start_seconds"] = start
    timeline["video_track_id"] = track.map { Double($0.id) }
    timeline["video_timescale"] = track.map { Double($0.scale) }
    return timeline
  }

  private func publish(_ index: Int, _ part: Part) throws {
    let processing = trace.map { _ in NativeHLSChunkReader.ProcessingTiming() }
    var completed = false
    defer {
      if let detail = processing?.finish(pipeline: "passthrough", stage: "index_publish",
        completed: completed, counters: ["rendition": index, "output_bytes": part.media?.count ?? 0]) {
        trace?(detail)
      }
    }
    guard var source = sources[index], !source.segments.isEmpty else { throw CancellationError() }
    let last = source.segments.count - 1
    guard cachedMediaBytes + (part.media?.count ?? 0) <= 96 * 1024 * 1024 else {
      throw NativeHLSFailureDetail.cacheCapacity(cachedMediaBytes)
    }
    if source.segments[last].parts.isEmpty, !part.independent, !source.segments[last].hasTransportPredecessor {
      throw NativeHLSError.invalidMedia
    }
    source.segments[last].parts.append(part)
    if source.indexingPrefetch { source.reachedLiveEdge = true }
    cachedMediaBytes += part.media?.count ?? 0
    sources[index] = source
    publishedParts += 1
    if source.segments[last].parts.count == 1 {
      traceMedia(.segment, index: index, segment: source.segments[last], part: 0, reason: "indexed")
    }
    #if DEBUG
    if capturesRequests {
      recordRequest("/produced/\(index)/\(source.segments[last].sequence)/\(source.segments[last].parts.count - 1)",
        started: Date(), served: true, bytes: part.media?.count)
    }
    #endif
    completed = true
  }

  enum PeriodBoundary: String, Sendable {
    case upstream
    case decodeClockGap = "decode_clock_gap"
    case programDateGap = "program_date_gap"
    case initializationChange = "initialization_change"

    var inferred: Bool { self != .upstream }
  }

  static func periodBoundary(previous: Segment?, entry: NativeCMAF.Entry, date: Date, period: Int,
                             previousMap: Data?, currentMap: Data?) -> PeriodBoundary? {
    guard let previous else { return nil }
    guard period == previous.discontinuity else { return .upstream }
    if abs(date.timeIntervalSince(previous.date.addingTimeInterval(previous.duration))) > 0.2 {
      return .programDateGap
    }
    guard previous.initializationRange == nil, previous.initialization != entry.initialization else { return nil }
    // A rotated URL alone is not a splice. Keep the decode clock so the first
    // fragment must still pass the same continuity check as any other segment.
    guard previous.sequence + 1 == entry.sequence, let previousMap, let currentMap,
      NativeCMAFRemuxer.Format.canContinuePassthrough(from: previousMap, to: currentMap)
    else { return .initializationChange }
    return nil
  }

  private func traceMedia(_ event: NativeHLSPlaybackDiagnostic.Event, index: Int,
                          segment: Segment, part number: Int, reason: String, previous: Int? = nil) {
    guard let trace, let source = sources[index], segment.parts.indices.contains(number) else { return }
    let part = segment.parts[number]
    var attributes = ["reason": reason, "format": segment.initialization == nil
      || segment.initializationRange != nil ? "ts" : "cmaf"]
    attributes["codecs"] = source.codecs
    attributes["period_reason"] = segment.periodReason?.rawValue
    attributes["resolution"] = source.resolution
    var metrics = part.timeline
    metrics["program_date_seconds"] = segment.date.timeIntervalSince1970
      + segment.parts.prefix(number).reduce(0) { $0 + $1.duration }
    metrics["part_duration_seconds"] = part.duration
    metrics["hold_back_seconds"] = source.liveHoldBack
    var counters = ["rendition": index, "active_rendition": lastActive,
      "sequence": segment.sequence, "part": number, "period": segment.discontinuity,
      "part_bytes": part.media?.count ?? 0, "independent": part.independent ? 1 : 0,
      "cached_media_bytes": cachedMediaBytes, "part_offset": part.offset, "part_length": part.length]
    counters["initialization_length"] = segment.initializationRange
    counters["previous_rendition"] = previous
    counters["bandwidth_bps"] = source.bandwidth
    trace(.init(event: event, attributes: attributes, metrics: metrics, counters: counters))
  }

  private func traceState(reason: String) {
    guard let trace else { return }
    for (index, source) in sources.sorted(by: { $0.key < $1.key }) {
      for segment in source.segments.suffix(2) {
        if !segment.parts.isEmpty {
          traceMedia(.state, index: index, segment: segment, part: 0, reason: reason)
        }
      }
    }
    #if DEBUG
    for request in traceRequests {
      trace(.init(event: .request,
        attributes: request.attributes.merging(["reason": reason]) { _, new in new },
        metrics: request.metrics, counters: request.counters))
    }
    #endif
  }
}
