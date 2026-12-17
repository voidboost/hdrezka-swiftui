import AVFoundation
import Defaults
import SwiftUI

extension Defaults.Keys {
    static let mirror = Key<URL>("mirror", default: Const.mirror)
    static let theme = Key<Theme>("theme", default: .system)
    static let defaultQuality = Key<DefaultQuality>("default_quality", default: .ask)

    static let playerFullscreen = Key<Bool>("player_fullscreen", default: false)
    static let hideMainWindow = Key<Bool>("hide_main_window", default: false)
    static let spatialAudio = Key<SpatialAudio>("spatial_audio", default: .off)
    static let videoGravity = Key<VideoGravity>("video_gravity", default: .fit)
    static let ambientLight = Key<Bool>("ambient_light", default: false)
    static let maxConcurrentDownloads = Key<Int>("max_concurrent_downloads", default: 5)
    static let mediaControlButtonIsSeeking = Key<Bool>("media_control_button_is_seeking", default: false)
    static let rate = Key<Float>("rate", default: 1.0)
    static let volume = Key<Float>("volume", default: 1.0)
    static let isMuted = Key<Bool>("is_muted", default: false)

    static let cache = Key<Cache>("cache", default: .all)

    static let useHeaders = Key<Bool>("use_headers", default: true)
    static let lastHdrezkaAppVersion = Key<String>("last_hdrezka_app_version", default: Const.lastHdrezkaAppVersion)
    static let isUserPremium = Key<Int?>("is_user_premium", default: nil)
    static let isLoggedIn = Key<Bool>("is_logged_in", default: false)
    static let allowedComments = Key<Bool>("allowed_comments", default: false)
    static let deviceUUID = Key<String?>("device_uuid", default: nil)
    static let isFirstLaunch = Key<Bool>("is_first_launch", default: true)

    static let snow = Key<Bool>("snow", default: true)
    static let forceSnow = Key<Bool>("force_snow", default: false)
    static let snowIntensity = Key<Double>("snow_intensity", default: 0.5)
    static let snowFallingOpacity = Key<Double>("snow_falling_opacity", default: 1)
    static let snowWind = Key<SnowWind>("snow_wind", default: SnowWind.calm)
    static let snowWindRandom = Key<Bool>("snow_wind_random", default: false)
    static let snowAccumulates = Key<Bool>("snow_accumulates", default: true)
    static let snowMelts = Key<Bool>("snow_melts", default: true)
    static let snowOnSurfaces = Key<Bool>("snow_on_surfaces", default: true)
}
