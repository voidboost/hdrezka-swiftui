import Alamofire
import AVFoundation
import Defaults
import Dependencies
import Foundation

class CustomAVPlayer: AVPlayer {
    private let loader: PlaylistResourceLoader

    init?(urls: [URL], subtitles: [MovieSubtitles]) {
        guard let customURL = urls.first?.replaceURLScheme(with: PlaylistResourceLoader.mainScheme) else {
            return nil
        }

        loader = PlaylistResourceLoader(urls: urls, subtitles: subtitles)

        super.init()

        let asset = AVURLAsset(url: customURL)
        asset.resourceLoader.setDelegate(loader, queue: loader.queue)

        let playerItem = AVPlayerItem(asset: asset)
        playerItem.allowedAudioSpatializationFormats = Defaults[.spatialAudio].format

        allowsExternalPlayback = true
        preventsDisplaySleepDuringVideoPlayback = true
        audiovisualBackgroundPlaybackPolicy = .pauses

        replaceCurrentItem(with: playerItem)
    }
}

private final class PlaylistResourceLoader: NSObject, AVAssetResourceLoaderDelegate, @unchecked Sendable {
    @Dependency(\.session) private var session

    static let mainScheme = "mainm3u8"
    private let fragmentsScheme = "fragmentsm3u8"
    private let subtitlesScheme = "subtitlesm3u8"
    private let extInfPrefix = "#EXTINF:"
    private let streamInfPrefix = "#EXT-X-STREAM-INF:"

    private let urls: [URL]
    private let subtitles: [MovieSubtitles]

    private var m3u8Data: Data?
    private var playlistDuration: Double = 0.0

    let queue = DispatchQueue(label: "resourceLoader")

    init(urls: [URL], subtitles: [MovieSubtitles]) {
        self.urls = urls
        self.subtitles = subtitles
    }

    func resourceLoader(_: AVAssetResourceLoader, shouldWaitForLoadingOfRequestedResource loadingRequest: AVAssetResourceLoadingRequest) -> Bool {
        guard let scheme = loadingRequest.request.url?.scheme else {
            return false
        }

        switch scheme {
        case Self.mainScheme:
            return handleMainRequest(loadingRequest)
        case fragmentsScheme:
            return handleFragments(loadingRequest)
        case subtitlesScheme:
            return handleSubtitles(loadingRequest)
        default:
            return false
        }
    }

    private func handleMainRequest(_ request: AVAssetResourceLoadingRequest) -> Bool {
        _ = session.request(urls.first!, method: .get, headers: [.userAgent(Const.userAgent)])
            .validate(statusCode: 200 ..< 400)
            .interceptor(FallbackInterceptor(urls: urls))
            .responseString(queue: queue) { [weak self] response in
                guard let self, !request.isCancelled else { return }

                guard let string = response.value,
                      let url = response.response?.url ?? response.request?.url,
                      !string.isEmpty,
                      response.error == nil
                else {
                    request.finishLoading(with: response.error ?? URLError(.zeroByteResource))
                    return
                }

                resolveMediaPlaylist(string, url: url) { [weak self] result in
                    guard let self, !request.isCancelled else { return }

                    switch result {
                    case let .success((playlist, playlistURL)):
                        processPlaylist(playlist, playlistURL)
                        finishRequestWithMainPlaylist(request)
                    case let .failure(error):
                        request.finishLoading(with: error)
                    }
                }
            }

        return true
    }

    private func resolveMediaPlaylist(_ string: String, url: URL, depth: Int = 0, completion: @escaping @Sendable (Result<(String, URL), any Error>) -> Void) {
        guard let variantURL = bestVariant(in: string, baseURL: url) else {
            completion(.success((string, url)))
            return
        }

        guard depth < 2 else {
            completion(.failure(URLError(.cannotParseResponse)))
            return
        }

        _ = session.request(variantURL, method: .get, headers: [.userAgent(Const.userAgent)])
            .validate(statusCode: 200 ..< 400)
            .responseString(queue: queue) { [weak self] response in
                guard let self else { return }

                guard let string = response.value, !string.isEmpty, response.error == nil else {
                    completion(.failure(response.error ?? URLError(.zeroByteResource)))
                    return
                }

                resolveMediaPlaylist(string, url: response.response?.url ?? variantURL, depth: depth + 1, completion: completion)
            }
    }

    private func bestVariant(in playlist: String, baseURL: URL) -> URL? {
        var best: (bandwidth: Int, url: URL)?
        var pendingBandwidth: Int?

        for line in playlistLines(playlist) {
            if line.hasPrefix(streamInfPrefix) {
                pendingBandwidth = line.firstMatch(of: #/(?:^|[:,])BANDWIDTH=(\d+)/#).flatMap { Int($0.1) } ?? 0
            } else if !line.hasPrefix("#"), let bandwidth = pendingBandwidth {
                pendingBandwidth = nil

                if let url = URL(string: line, relativeTo: baseURL)?.absoluteURL, bandwidth > best?.bandwidth ?? -1 {
                    best = (bandwidth, url)
                }
            }
        }

        return best?.url
    }

    private func handleFragments(_ request: AVAssetResourceLoadingRequest) -> Bool {
        guard let data = m3u8Data else {
            return false
        }

        request.dataRequest?.respond(with: data)
        request.finishLoading()

        return true
    }

    private func handleSubtitles(_ request: AVAssetResourceLoadingRequest) -> Bool {
        guard let url = request.request.url,
              let subtitles = subtitles.first(where: { $0.lang == url.host() }),
              let data = createSubtitlesm3u8(withDuration: playlistDuration, subtitles: subtitles).data(using: .utf8)
        else {
            return false
        }

        request.dataRequest?.respond(with: data)
        request.finishLoading()

        return true
    }

    private func processPlaylist(_ string: String, _ url: URL) {
        var duration = 0.0

        let newLines = playlistLines(string).map { line in
            if line.hasPrefix(extInfPrefix) {
                duration += getDuration(line)

                return line
            } else if line.hasPrefix("#") {
                return line.replacing(#/([:,])URI="([^"]*)"/#) { match in
                    "\(match.1)URI=\"\(resolve(String(match.2), against: url))\""
                }
            } else {
                return resolve(line, against: url)
            }
        }

        playlistDuration = duration
        m3u8Data = newLines.joined(separator: "\n").data(using: .utf8)
    }

    private func playlistLines(_ playlist: String) -> [String] {
        playlist
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    private func resolve(_ uri: String, against baseURL: URL) -> String {
        URL(string: uri, relativeTo: baseURL)?.absoluteString ?? uri
    }

    private func getDuration(_ line: String) -> Double {
        Double(line.dropFirst(extInfPrefix.count).prefix { $0 != "," }.trimmingCharacters(in: .whitespaces)) ?? 0.0
    }

    private func finishRequestWithMainPlaylist(_ request: AVAssetResourceLoadingRequest) {
        guard let data = createMainm3u8().data(using: .utf8) else {
            return
        }

        request.dataRequest?.respond(with: data)
        request.finishLoading()
    }

    private func createMainm3u8() -> String {
        """
        #EXTM3U
        \(subtitles
            .map { "#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID=\"subs\",NAME=\"\($0.name)\",DEFAULT=NO,AUTOSELECT=NO,FORCED=NO,URI=\"subtitlesm3u8://\($0.lang)\",LANGUAGE=\"\($0.lang.replacingOccurrences(of: "ua", with: "uk"))\""
            }
            .joined(separator: "\n"))
        \(subtitles.isEmpty ? "#EXT-X-STREAM-INF:BANDWIDTH=1280000,CLOSED-CAPTIONS=NONE\nfragmentsm3u8://foo" : "#EXT-X-STREAM-INF:BANDWIDTH=1280000,SUBTITLES=\"subs\",CLOSED-CAPTIONS=NONE\nfragmentsm3u8://foo")
        """
    }

    private func createSubtitlesm3u8(withDuration duration: Double, subtitles: MovieSubtitles) -> String {
        """
        #EXTM3U
        #EXT-X-VERSION:3
        #EXT-X-MEDIA-SEQUENCE:1
        #EXT-X-PLAYLIST-TYPE:VOD
        #EXT-X-ALLOW-CACHE:NO
        #EXT-X-TARGETDURATION:\(max(Int(duration.rounded(.up)), 1))
        #EXTINF:\(String(format: "%.3f", duration)), no desc
        \(subtitles.link)
        #EXT-X-ENDLIST
        """
    }
}

private extension URL {
    func replaceURLScheme(with scheme: String) -> URL? {
        guard var urlComponents = URLComponents(url: self, resolvingAgainstBaseURL: true) else { return nil }

        urlComponents.scheme = scheme

        return urlComponents.url
    }
}

private final class FallbackInterceptor: RequestInterceptor, @unchecked Sendable {
    private let urls: [URL]
    private let lock = NSLock()
    private var currentIndex = 0

    init(urls: [URL]) {
        self.urls = urls
    }

    func adapt(_ urlRequest: URLRequest, for _: Session, completion: @escaping (Result<URLRequest, Error>) -> Void) {
        lock.lock()
        let url = urls[currentIndex]
        lock.unlock()

        var request = urlRequest
        request.url = url

        completion(.success(request))
    }

    func retry(_: Request, for _: Session, dueTo _: Error, completion: @escaping (RetryResult) -> Void) {
        lock.lock()
        defer { lock.unlock() }

        let nextIndex = currentIndex + 1

        guard nextIndex < urls.count else {
            completion(.doNotRetry)
            return
        }

        currentIndex = nextIndex
        completion(.retry)
    }
}
