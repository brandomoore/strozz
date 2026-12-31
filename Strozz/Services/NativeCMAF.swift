import Foundation

enum NativeHLSError: String, Error, Sendable {
  case unsupported = "This stream uses a format the native player cannot index."
  case transition = "The stream changed format or entered a discontinuity."
  case invalidMedia = "The stream's media timeline could not be verified."
  case unavailable = "The native live stream is unavailable."
  case timeout = "The native live stream did not respond in time."
  case indexerOverrun = "The native stream indexer could not keep up with the incoming data."
  case transportTable = "The transport stream has an unsupported program table."
  case transportCodec = "The transport stream does not contain H.264 and AAC."
  case transportKeyframe = "The transport segment did not start at a verified H.264 keyframe."
  case partDuration = "A partial segment exceeded the supported duration."

  static func classify(_ error: Error) -> Self {
    if let detail = error as? NativeHLSFailureDetail { return detail.reason }
    return error as? Self ?? .unavailable
  }
}

/// Structured evidence only: never retain signed URLs, headers, or server error prose.
enum NativeHLSFailureDetail: Error, Sendable, Equatable {
  case httpStatus(Int)
  case timestampInterval(UInt64)
  case transportContinuity
  case transportDuration(actual: Double, expected: Double)
  case cacheCapacity(Int)
  case isoBox(type: UInt64, bytes: UInt64)
  case transportFinalization(video: Int, audio: Int)
  case transportRemainder(video: Int, audio: Int)
  case pesLength(actual: Int, expected: Int)
  case partBoundary(videoTicks: UInt64, maximumTicks: UInt64, firstSampleTicks: UInt64,
                    scale: UInt64, videoSamples: Int, audioSamples: Int)

  var reason: NativeHLSError {
    switch self {
    case .httpStatus, .cacheCapacity: .unavailable
    case .timestampInterval, .transportContinuity, .transportDuration: .transition
    case .isoBox: .unsupported
    case .transportFinalization, .transportRemainder, .pesLength: .invalidMedia
    case .partBoundary: .partDuration
    }
  }

  var code: String {
    switch self {
    case .httpStatus: "http_status"
    case .timestampInterval: "transport_timestamp_interval"
    case .transportContinuity: "transport_packet_continuity"
    case .transportDuration: "transport_duration_mismatch"
    case .cacheCapacity: "media_cache_capacity"
    case .isoBox: "unsupported_iso_box"
    case .transportFinalization: "transport_final_video_timing"
    case .transportRemainder: "transport_final_unpaired_samples"
    case .pesLength: "transport_incomplete_pes"
    case .partBoundary: "partial_sample_boundary"
    }
  }
}

struct NativeHLSFailureDiagnostic: Sendable {
  let attributes: [String: String]
  let metrics: [String: Double]
  let counters: [String: Int]

  init(error: Error, operation: String, rendition: Int?, active: Int, fatal: Bool) {
    let nsError = error as NSError
    var attributes = ["operation": operation, "scope": fatal ? "engine" : "rendition",
      "reason": NativeHLSError.classify(error).rawValue,
      "error_domain": nsError.domain, "error_code": String(nsError.code)]
    var metrics: [String: Double] = ["native_event_uptime_seconds": ProcessInfo.processInfo.systemUptime]
    var counters = ["active_rendition": active]
    counters["rendition"] = rendition
    if let detail = error as? NativeHLSFailureDetail {
      attributes["detail"] = detail.code
      switch detail {
      case .httpStatus(let status): counters["http_status"] = status
      case .timestampInterval(let ticks): metrics["timestamp_interval_seconds"] = Double(ticks) / 90_000
      case .transportDuration(let actual, let expected):
        metrics["actual_duration_seconds"] = actual
        metrics["expected_duration_seconds"] = expected
      case .cacheCapacity(let bytes): counters["cached_media_bytes"] = bytes
      case .isoBox(let type, let bytes):
        counters["iso_box_type"] = Int(clamping: type)
        counters["iso_box_bytes"] = Int(clamping: bytes)
      case .transportFinalization(let video, let audio), .transportRemainder(let video, let audio):
        counters["pending_video_samples"] = video
        counters["pending_audio_samples"] = audio
      case .pesLength(let actual, let expected):
        counters["pes_actual_bytes"] = actual
        counters["pes_expected_bytes"] = expected
      case .partBoundary(let ticks, let maximum, let first, let scale, let video, let audio):
        counters["incoming_video_ticks"] = Int(clamping: ticks)
        counters["maximum_video_ticks"] = Int(clamping: maximum)
        counters["first_video_sample_ticks"] = Int(clamping: first)
        counters["video_timescale"] = Int(clamping: scale)
        counters["incoming_video_samples"] = video
        counters["incoming_audio_samples"] = audio
      case .transportContinuity: break
      }
    }
    self.attributes = attributes
    self.metrics = metrics
    self.counters = counters
  }
}

struct NativeHLSPlaybackDiagnostic: Sendable {
  enum Event: String, Sendable {
    case segment = "native_hls_segment_timing"
    case rendition = "native_hls_rendition_switch"
    case state = "native_hls_rendition_state"
    case request = "native_hls_request"
    case delivery = "native_hls_delivery_timing"
  }

  let event: Event
  let attributes: [String: String]
  let metrics: [String: Double]
  let counters: [String: Int]

  init(event: Event, attributes: [String: String], metrics: [String: Double], counters: [String: Int],
       uptime: Double = ProcessInfo.processInfo.systemUptime) {
    self.event = event
    self.attributes = attributes
    var metrics = metrics
    metrics["native_event_uptime_seconds"] = uptime
    self.metrics = metrics
    self.counters = counters
  }
}

/// Byte-level indexing only: encoded audio/video remains on Twitch's CDN.
enum NativeCMAF {
  struct Box {
    let type: String
    let payload: Data
  }

  static func integer(_ data: Data, _ offset: Int, _ count: Int = 4) throws -> UInt64 {
    guard offset >= 0, count <= 8, offset <= data.count - count else {
      throw NativeHLSError.invalidMedia
    }
    return data.dropFirst(offset).prefix(count).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
  }

  static func boxes(_ data: Data) throws -> [Box] {
    var result: [Box] = []
    var offset = 0
    while offset < data.count {
      guard data.count - offset >= 8 else { throw NativeHLSError.invalidMedia }
      let size = try integer(data, offset)
      let header = size == 1 ? 16 : 8
      let length = size == 1 ? try integer(data, offset + 8, 8) : size
      guard length >= header, length <= 32 * 1024 * 1024,
        length <= data.count - offset else { throw NativeHLSError.invalidMedia }
      let type = String(decoding: data.dropFirst(offset + 4).prefix(4), as: UTF8.self)
      result.append(Box(type: type, payload: data.subdata(in: offset + header..<offset + Int(length))))
      offset += Int(length)
    }
    return result
  }

  static func child(_ data: Data, _ name: String) throws -> Data {
    let found = try boxes(data).filter { $0.type == name }
    guard found.count == 1 else { throw NativeHLSError.invalidMedia }
    return found[0].payload
  }

  struct Track: Sendable, Equatable {
    let id: UInt64
    let scale: UInt64
    let duration: UInt64
    let flags: UInt64
    let size: UInt64

    init(id: UInt64, scale: UInt64, duration: UInt64, flags: UInt64, size: UInt64 = 0) {
      self.id = id; self.scale = scale; self.duration = duration; self.flags = flags; self.size = size
    }
  }

  static func videoTrack(_ initialization: Data) throws -> Track {
    try track(initialization, handler: "vide")
  }

  static func track(_ initialization: Data, handler name: String) throws -> Track {
    let moov = try child(initialization, "moov")
    for box in try boxes(moov) where box.type == "trak" {
      let mdia = try child(box.payload, "mdia")
      let handler = try child(mdia, "hdlr")
      guard String(decoding: handler.dropFirst(8).prefix(4), as: UTF8.self) == name else { continue }
      let tkhd = try child(box.payload, "tkhd")
      let mdhd = try child(mdia, "mdhd")
      let id = try integer(tkhd, tkhd.first == 1 ? 20 : 12)
      let scale = try integer(mdhd, mdhd.first == 1 ? 20 : 12)
      guard scale > 0 else { throw NativeHLSError.invalidMedia }
      for entry in try boxes(child(moov, "mvex")) where entry.type == "trex" {
        if try integer(entry.payload, 4) == id {
          return Track(id: id, scale: scale, duration: try integer(entry.payload, 12),
                       flags: try integer(entry.payload, 20), size: try integer(entry.payload, 16))
        }
      }
    }
    throw NativeHLSError.unsupported
  }

  struct Timing: Sendable {
    let start: Double
    let duration: Double
    let durationTicks: UInt64
    let independent: Bool
  }

  struct FragmentTiming: Sendable {
    let version: UInt8
    let decodeTime: UInt64
    let duration: UInt64
    let samples: Int
    let firstComposition: Int64
    let independent: Bool
  }

  static func partTickBounds(scale: UInt64) throws -> (minimum: UInt64, maximum: UInt64) {
    guard scale > 0, scale <= UInt32.max else { throw NativeHLSError.invalidMedia }
    return ((scale * 765 + 1999) / 2000, scale * 45 / 100)
  }

  static func shouldFlushPart(accumulated: UInt64, next: UInt64, scale: UInt64) throws -> Bool {
    let maximum = try partTickBounds(scale: scale).maximum
    guard accumulated <= maximum, next > 0, next <= maximum else { throw NativeHLSError.partDuration }
    return accumulated > 0 && next > maximum - accumulated
  }

  static func timing(_ moof: Data, track: Track) throws -> Timing {
    let value = try fragmentTiming(moof, track: track)
    return Timing(start: Double(value.decodeTime) / Double(track.scale),
      duration: Double(value.duration) / Double(track.scale), durationTicks: value.duration,
      independent: value.independent)
  }

  static func fragmentTiming(_ moof: Data, track: Track) throws -> FragmentTiming {
    for box in try boxes(moof) where box.type == "traf" {
      let tfhd = try child(box.payload, "tfhd")
      guard try integer(tfhd, 4) == track.id else { continue }
      let flags = try integer(tfhd, 0) & 0xFFFFFF
      guard flags & 1 == 0 else { throw NativeHLSError.unsupported }
      var position = 8 + (flags & 2 != 0 ? 4 : 0)
      var duration = track.duration
      if flags & 8 != 0 {
        duration = try integer(tfhd, position)
        position += 4
      }
      if flags & 16 != 0 { position += 4 }
      let defaults = flags & 32 != 0 ? try integer(tfhd, position) : track.flags
      let tfdt = try child(box.payload, "tfdt")
      guard let version = tfdt.first, version <= 1 else { throw NativeHLSError.invalidMedia }
      let start = try integer(tfdt, 4, tfdt.first == 1 ? 8 : 4)
      var total: UInt64 = 0
      var firstFlags: UInt64?
      var firstComposition: Int64?
      var samples = 0
      for run in try boxes(box.payload) where run.type == "trun" {
        let flags = try integer(run.payload, 0) & 0xFFFFFF
        let count = try integer(run.payload, 4)
        guard count <= 100_000, run.payload.first == 0 || run.payload.first == 1 else {
          throw NativeHLSError.invalidMedia
        }
        samples += Int(count)
        guard samples <= 100_000 else { throw NativeHLSError.invalidMedia }
        var offset = 8 + (flags & 1 != 0 ? 4 : 0)
        var initialFlags = defaults
        if flags & 4 != 0 {
          initialFlags = try integer(run.payload, offset)
          offset += 4
        }
        for index in 0..<count {
          let sampleDuration = flags & 0x100 != 0 ? try integer(run.payload, offset) : duration
          if flags & 0x100 != 0 { offset += 4 }
          if flags & 0x200 != 0 { offset += 4 }
          var sampleFlags = index == 0 ? initialFlags : defaults
          if flags & 0x400 != 0 {
            sampleFlags = try integer(run.payload, offset)
            offset += 4
          }
          var composition: Int64 = 0
          if flags & 0x800 != 0 {
            let value = UInt32(try integer(run.payload, offset))
            composition = run.payload.first == 1 ? Int64(Int32(bitPattern: value)) : Int64(value)
            offset += 4
          }
          guard sampleDuration > 0, offset <= run.payload.count else { throw NativeHLSError.invalidMedia }
          total += sampleDuration
          if firstFlags == nil { firstFlags = sampleFlags }
          if firstComposition == nil { firstComposition = composition }
        }
      }
      guard total > 0, let firstFlags, let firstComposition else { throw NativeHLSError.invalidMedia }
      return FragmentTiming(version: version, decodeTime: start, duration: total, samples: samples,
        firstComposition: firstComposition, independent: firstFlags & 0x10000 == 0)
    }
    throw NativeHLSError.invalidMedia
  }

  struct Entry: Sendable {
    let sequence: Int
    let url: URL
    let duration: Double?
    let date: Date?
    let initialization: URL?
    let discontinuity: Int
    let tags: [String]

    func completedURL(in bytes: Data, playlist: URL) throws -> URL? {
      let refreshed = try NativeCMAF.manifest(String(decoding: bytes, as: UTF8.self), url: playlist)
      guard duration == nil, let initialization,
        let final = refreshed.entries.first(where: { $0.sequence == sequence }),
        final.duration != nil, final.initialization == initialization,
        final.discontinuity == discontinuity,
        date == nil || final.date == date else { return nil }
      return final.url
    }
  }

  struct Manifest: Sendable {
    let initialization: URL?
    let targetDuration: Int
    let discontinuity: Int
    let entries: [Entry]
    let ended: Bool
    let hasPrefetch: Bool
  }

  static func attributes(_ line: String) -> [String: String] {
    var quoted = false
    var field = ""
    var fields: [String] = []
    for character in line {
      if character == "\"" { quoted.toggle() }
      if character == ",", !quoted { fields.append(field); field = "" } else { field.append(character) }
    }

    fields.append(field)
    return fields.reduce(into: [:]) { result, field in
      let pair = field.split(separator: "=", maxSplits: 1).map(String.init)
      if pair.count == 2 { result[pair[0]] = pair[1].trimmingCharacters(in: CharacterSet(charactersIn: "\"")) }
    }
  }

  static func renditionIdentity(_ attributes: [String: String]) -> String {
    attributes["STABLE-VARIANT-ID"]
      ?? "\(attributes["RESOLUTION"] ?? "audio")-\(attributes["FRAME-RATE"] ?? "0")"
  }

  static func isAudioOnlyVariant(_ line: String) -> Bool {
    let fields = attributes(String(line.dropFirst("#EXT-X-STREAM-INF:".count)))
    if fields["VIDEO"] == "audio_only" { return true }
    let codecs = (fields["CODECS"] ?? "").split(separator: ",")
    return fields["RESOLUTION"] == nil && !codecs.isEmpty
      && codecs.allSatisfy { $0.hasPrefix("mp4a") || $0.hasPrefix("ac-3") || $0.hasPrefix("ec-3") }
  }

  static func manifest(_ text: String, url: URL) throws -> Manifest {
    guard text.hasPrefix("#EXTM3U") else { throw NativeHLSError.invalidMedia }
    let fractionalDate = ISO8601DateFormatter()
    fractionalDate.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    let wholeDate = ISO8601DateFormatter()
    wholeDate.formatOptions = [.withInternetDateTime]
    var map: URL?
    var sequence: Int?
    var discontinuity = 0
    var targetDuration = 6
    var duration: Double?
    var date: Date?
    var explicitDate = false
    var entries: [Entry] = []
    var prefetch = false
    var ended = false
    var tags: [String] = []
    for raw in text.components(separatedBy: .newlines) {
      let line = raw.trimmingCharacters(in: .whitespaces)
      let value = line.split(separator: ":", maxSplits: 1).dropFirst().first.map(String.init) ?? ""
      if line == "#EXT-X-GAP"
        || line.hasPrefix("#EXT-X-KEY:") || line.hasPrefix("#EXT-X-BYTERANGE:") {
        throw NativeHLSError.transition
      }
      if line == "#EXT-X-DISCONTINUITY" || line == "#EXT-X-PREFETCH-DISCONTINUITY" {
        discontinuity += 1
        date = nil
        explicitDate = false
      } else if line == "#EXT-X-ENDLIST" {
        ended = true
      } else if line.hasPrefix("#EXT-X-DATERANGE:") {
        tags.append(line)
      } else if line.hasPrefix("#EXT-X-MEDIA-SEQUENCE:") {
        sequence = Int(value)
      } else if line.hasPrefix("#EXT-X-TARGETDURATION:") {
        guard let target = Int(value), (1...10).contains(target) else { throw NativeHLSError.invalidMedia }
        targetDuration = target
      } else if line.hasPrefix("#EXT-X-DISCONTINUITY-SEQUENCE:") {
        guard let number = Int(value) else { throw NativeHLSError.invalidMedia }
        discontinuity = number
      } else if line.hasPrefix("#EXT-X-MAP:") {
        let attrs = attributes(value)
        guard attrs["BYTERANGE"] == nil, let path = attrs["URI"] else { throw NativeHLSError.unsupported }
        map = URL(string: path, relativeTo: url)?.absoluteURL
      } else if line.hasPrefix("#EXT-X-PROGRAM-DATE-TIME:") {
        date = fractionalDate.date(from: value) ?? wholeDate.date(from: value)
        guard date != nil else { throw NativeHLSError.invalidMedia }
        explicitDate = true
      } else if line.hasPrefix("#EXTINF:") {
        duration = value.split(separator: ",").first.flatMap { Double($0) }
        guard let duration, duration.isFinite, duration > 0, duration <= 10 else { throw NativeHLSError.invalidMedia }
      } else if line.hasPrefix("#EXT-X-TWITCH-PREFETCH:") || line.hasPrefix("#EXT-X-PREFETCH:")
        || (!line.isEmpty && !line.hasPrefix("#")) {
        let isPrefetch = line.hasPrefix("#")
        let path = isPrefetch ? value : line
        guard let number = sequence, let media = URL(string: path, relativeTo: url)?.absoluteURL,
          media.scheme == "https" else { throw NativeHLSError.invalidMedia }
        entries.append(Entry(sequence: number, url: media, duration: isPrefetch ? nil : duration,
                             date: isPrefetch && !explicitDate ? nil : date, initialization: map,
                             discontinuity: discontinuity, tags: tags))
        tags.removeAll()
        sequence = number + 1
        if let duration { date = date?.addingTimeInterval(duration) }
        duration = nil
        explicitDate = false
        prefetch = prefetch || isPrefetch
      }
    }
    guard !entries.isEmpty, map == nil || map?.scheme == "https",
      entries.contains(where: { $0.date != nil }) else { throw NativeHLSError.unsupported }
    return Manifest(initialization: map, targetDuration: targetDuration, discontinuity: discontinuity, entries: entries, ended: ended, hasPrefetch: prefetch)
  }
}
