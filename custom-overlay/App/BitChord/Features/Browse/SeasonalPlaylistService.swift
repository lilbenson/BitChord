import BitChordCore
import Foundation
import InnerTube
import Observation
import SwiftUI

/// Festival & seasonal themes dynamically selected by combining the device's Gregorian and
/// Chinese (lunar) calendars. Eight festival windows take priority; all other dates fall back
/// cleanly to Spring / Summer / Autumn / Winter.
enum SeasonalTheme: String, Codable, CaseIterable, Hashable, Sendable {
    // 8 priority festival windows
    case springFestival
    case valentinesDay
    case graduationSeason
    case qixiFestival
    case midAutumnFestival
    case halloween
    case christmas
    case newYearEve

    // 4 seasonal fallbacks
    case spring
    case summer
    case autumn
    case winter

    var isFestival: Bool {
        switch self {
        case .springFestival, .valentinesDay, .graduationSeason, .qixiFestival,
             .midAutumnFestival, .halloween, .christmas, .newYearEve:
            return true
        case .spring, .summer, .autumn, .winter:
            return false
        }
    }

    var localizedTitle: String {
        let zh = LanguageBundle.isTraditionalChinese
        switch self {
        case .springFestival: return zh ? "新春賀歲精選" : "Lunar New Year Picks"
        case .valentinesDay: return zh ? "情人節浪漫特輯" : "Valentine's Romance"
        case .graduationSeason: return zh ? "畢業季青春回憶" : "Graduation Memories"
        case .qixiFestival: return zh ? "七夕情歌精選" : "Qixi Love Songs"
        case .midAutumnFestival: return zh ? "中秋月夜好時光" : "Mid-Autumn Moonlight"
        case .halloween: return zh ? "萬聖節暗夜派對" : "Halloween Night Party"
        case .christmas: return zh ? "聖誕冬日氛圍" : "Christmas Warmth"
        case .newYearEve: return zh ? "跨年倒數派對" : "New Year's Eve Party"
        case .spring: return zh ? "春日輕快旋律" : "Spring Breeze Picks"
        case .summer: return zh ? "盛夏清涼歌單" : "Summer Vibes"
        case .autumn: return zh ? "秋日微風抒情" : "Autumn Acoustic & Chill"
        case .winter: return zh ? "冬日暖心精選" : "Cozy Winter Warmth"
        }
    }

    var localizedSubtitle: String {
        let zh = LanguageBundle.isTraditionalChinese
        switch self {
        case .springFestival: return zh ? "農曆新年必聽・喜氣團圓應景歌單" : "Festive favourites for the Lunar New Year"
        case .valentinesDay: return zh ? "甜蜜告白與微醺情歌・陪伴約會時光" : "Sweet love songs for date night"
        case .graduationSeason: return zh ? "鳳凰花開・獻給青春與啟程的歌" : "Anthems for friendship and new beginnings"
        case .qixiFestival: return zh ? "農曆七夕浪漫星夜・心動華語與西洋情歌" : "Romantic tracks under the Qixi starlight"
        case .midAutumnFestival: return zh ? "花好月圓・賞月烤肉與夜色抒情精選" : "Moonlit ballads & cosy autumn gatherings"
        case .halloween: return zh ? "神秘暗黑節奏與狂歡派對歌單" : "Spooky grooves & midnight party hits"
        case .christmas: return zh ? "平安夜與聖誕節必備・溫馨經典與冬日爵士" : "Holiday classics & cosy winter jazz"
        case .newYearEve: return zh ? "迎接新年・高能量派對與年度回顧金曲" : "High-energy countdown & year-end hits"
        case .spring: return zh ? "換季應景歌單・清新民謠與舒心流行" : "Fresh indie & upbeat melodies for spring"
        case .summer: return zh ? "仲夏應景歌單・海風律動與清爽節奏" : "Sun-soaked beats & breezy summer anthems"
        case .autumn: return zh ? "入秋應景歌單・溫柔木吉他與城市夜色" : "Warm acoustic & late-night autumn chill"
        case .winter: return zh ? "嚴冬應景歌單・療癒鋼琴與暖心抒情" : "Warm ballads & comforting winter sounds"
        }
    }

    var badgeText: String {
        let zh = LanguageBundle.isTraditionalChinese
        switch self {
        case .springFestival: return zh ? "農曆春節" : "LUNAR NEW YEAR"
        case .valentinesDay: return zh ? "情人節限定" : "VALENTINE'S"
        case .graduationSeason: return zh ? "畢業季特輯" : "GRADUATION"
        case .qixiFestival: return zh ? "農曆七夕" : "QIXI"
        case .midAutumnFestival: return zh ? "農曆中秋" : "MID-AUTUMN"
        case .halloween: return zh ? "萬聖節限定" : "HALLOWEEN"
        case .christmas: return zh ? "聖誕限定" : "CHRISTMAS"
        case .newYearEve: return zh ? "跨年限定" : "NEW YEAR"
        case .spring: return zh ? "春季精選" : "SPRING"
        case .summer: return zh ? "夏季精選" : "SUMMER"
        case .autumn: return zh ? "秋季精選" : "AUTUMN"
        case .winter: return zh ? "冬季精選" : "WINTER"
        }
    }

    var symbolName: String {
        switch self {
        case .springFestival: return "sparkles"
        case .valentinesDay: return "heart.fill"
        case .graduationSeason: return "graduationcap.fill"
        case .qixiFestival: return "moon.stars.fill"
        case .midAutumnFestival: return "moon.fill"
        case .halloween: return "theatermasks.fill"
        case .christmas: return "snowflake"
        case .newYearEve: return "party.popper.fill"
        case .spring: return "leaf.fill"
        case .summer: return "sun.max.fill"
        case .autumn: return "wind"
        case .winter: return "cloud.snow.fill"
        }
    }

    var accentColor: Color {
        switch self {
        case .springFestival: return Color(red: 0.96, green: 0.28, blue: 0.26)
        case .valentinesDay: return Color(red: 0.98, green: 0.30, blue: 0.52)
        case .graduationSeason: return Color(red: 0.36, green: 0.68, blue: 0.98)
        case .qixiFestival: return Color(red: 0.72, green: 0.48, blue: 0.98)
        case .midAutumnFestival: return Color(red: 0.98, green: 0.74, blue: 0.28)
        case .halloween: return Color(red: 0.98, green: 0.48, blue: 0.16)
        case .christmas: return Color(red: 0.94, green: 0.26, blue: 0.32)
        case .newYearEve: return Color(red: 0.98, green: 0.78, blue: 0.24)
        case .spring: return Color(red: 0.96, green: 0.54, blue: 0.68)
        case .summer: return Color(red: 0.20, green: 0.78, blue: 0.88)
        case .autumn: return Color(red: 0.92, green: 0.54, blue: 0.26)
        case .winter: return Color(red: 0.52, green: 0.74, blue: 0.98)
        }
    }

    /// Multi-layer dark editorial poster gradient stops (3 coordinated colors per variant)
    /// designed in Apple Music / Spotify editorial playlist style.
    func posterPalette(variant: Int) -> (top: Color, mid: Color, bottom: Color, glow: Color) {
        let idx = abs(variant) % 4
        switch self {
        case .christmas:
            switch idx {
            case 0: // 酒紅 × 松綠 × 冬夜靛藍
                return (Color(red: 0.40, green: 0.08, blue: 0.15), Color(red: 0.08, green: 0.23, blue: 0.18), Color(red: 0.06, green: 0.10, blue: 0.20), Color(red: 0.96, green: 0.36, blue: 0.40))
            case 1: // 深松林綠 × 暖金琥珀 × 夜藍
                return (Color(red: 0.07, green: 0.25, blue: 0.19), Color(red: 0.12, green: 0.17, blue: 0.28), Color(red: 0.06, green: 0.08, blue: 0.15), Color(red: 0.96, green: 0.76, blue: 0.36))
            case 2: // 冬季靛藍 × 絲絨酒紅 × 深夜黑
                return (Color(red: 0.10, green: 0.17, blue: 0.34), Color(red: 0.32, green: 0.09, blue: 0.17), Color(red: 0.07, green: 0.07, blue: 0.13), Color(red: 0.58, green: 0.78, blue: 1.00))
            default: // 暖爐紅棕 × 松針綠 × 炭夜
                return (Color(red: 0.45, green: 0.14, blue: 0.14), Color(red: 0.16, green: 0.20, blue: 0.18), Color(red: 0.07, green: 0.08, blue: 0.12), Color(red: 0.98, green: 0.62, blue: 0.40))
            }
        case .springFestival:
            switch idx {
            case 0: return (Color(red: 0.52, green: 0.08, blue: 0.12), Color(red: 0.28, green: 0.06, blue: 0.10), Color(red: 0.10, green: 0.05, blue: 0.07), Color(red: 0.98, green: 0.76, blue: 0.34))
            case 1: return (Color(red: 0.46, green: 0.14, blue: 0.09), Color(red: 0.34, green: 0.07, blue: 0.12), Color(red: 0.11, green: 0.05, blue: 0.06), Color(red: 0.98, green: 0.42, blue: 0.32))
            case 2: return (Color(red: 0.36, green: 0.09, blue: 0.16), Color(red: 0.42, green: 0.18, blue: 0.08), Color(red: 0.10, green: 0.06, blue: 0.07), Color(red: 0.98, green: 0.80, blue: 0.42))
            default: return (Color(red: 0.48, green: 0.10, blue: 0.14), Color(red: 0.22, green: 0.10, blue: 0.16), Color(red: 0.09, green: 0.05, blue: 0.08), Color(red: 0.98, green: 0.66, blue: 0.38))
            }
        case .valentinesDay:
            switch idx {
            case 0: return (Color(red: 0.48, green: 0.10, blue: 0.24), Color(red: 0.25, green: 0.07, blue: 0.22), Color(red: 0.09, green: 0.05, blue: 0.12), Color(red: 1.00, green: 0.42, blue: 0.62))
            case 1: return (Color(red: 0.38, green: 0.10, blue: 0.30), Color(red: 0.44, green: 0.12, blue: 0.22), Color(red: 0.10, green: 0.05, blue: 0.11), Color(red: 0.96, green: 0.56, blue: 0.72))
            case 2: return (Color(red: 0.46, green: 0.14, blue: 0.22), Color(red: 0.18, green: 0.09, blue: 0.26), Color(red: 0.08, green: 0.05, blue: 0.12), Color(red: 0.98, green: 0.48, blue: 0.54))
            default: return (Color(red: 0.32, green: 0.10, blue: 0.28), Color(red: 0.34, green: 0.11, blue: 0.20), Color(red: 0.09, green: 0.05, blue: 0.10), Color(red: 0.94, green: 0.46, blue: 0.78))
            }
        case .graduationSeason:
            switch idx {
            case 0: return (Color(red: 0.10, green: 0.26, blue: 0.48), Color(red: 0.12, green: 0.17, blue: 0.36), Color(red: 0.06, green: 0.09, blue: 0.18), Color(red: 0.44, green: 0.76, blue: 1.00))
            case 1: return (Color(red: 0.14, green: 0.30, blue: 0.44), Color(red: 0.26, green: 0.16, blue: 0.34), Color(red: 0.07, green: 0.09, blue: 0.17), Color(red: 0.98, green: 0.70, blue: 0.44))
            case 2: return (Color(red: 0.12, green: 0.22, blue: 0.44), Color(red: 0.10, green: 0.26, blue: 0.32), Color(red: 0.06, green: 0.10, blue: 0.16), Color(red: 0.48, green: 0.86, blue: 0.92))
            default: return (Color(red: 0.18, green: 0.22, blue: 0.46), Color(red: 0.12, green: 0.16, blue: 0.32), Color(red: 0.06, green: 0.08, blue: 0.16), Color(red: 0.62, green: 0.74, blue: 1.00))
            }
        case .qixiFestival:
            switch idx {
            case 0: return (Color(red: 0.24, green: 0.12, blue: 0.44), Color(red: 0.13, green: 0.10, blue: 0.32), Color(red: 0.06, green: 0.06, blue: 0.16), Color(red: 0.78, green: 0.56, blue: 1.00))
            case 1: return (Color(red: 0.16, green: 0.14, blue: 0.42), Color(red: 0.32, green: 0.12, blue: 0.32), Color(red: 0.07, green: 0.06, blue: 0.15), Color(red: 0.96, green: 0.56, blue: 0.84))
            case 2: return (Color(red: 0.28, green: 0.12, blue: 0.38), Color(red: 0.12, green: 0.16, blue: 0.36), Color(red: 0.06, green: 0.07, blue: 0.16), Color(red: 0.62, green: 0.72, blue: 1.00))
            default: return (Color(red: 0.20, green: 0.10, blue: 0.40), Color(red: 0.22, green: 0.12, blue: 0.30), Color(red: 0.06, green: 0.06, blue: 0.14), Color(red: 0.86, green: 0.64, blue: 0.98))
            }
        case .midAutumnFestival:
            switch idx {
            case 0: return (Color(red: 0.14, green: 0.18, blue: 0.36), Color(red: 0.26, green: 0.18, blue: 0.12), Color(red: 0.07, green: 0.09, blue: 0.16), Color(red: 0.98, green: 0.78, blue: 0.36))
            case 1: return (Color(red: 0.22, green: 0.20, blue: 0.34), Color(red: 0.14, green: 0.16, blue: 0.28), Color(red: 0.07, green: 0.08, blue: 0.15), Color(red: 0.96, green: 0.84, blue: 0.52))
            case 2: return (Color(red: 0.30, green: 0.20, blue: 0.12), Color(red: 0.14, green: 0.16, blue: 0.30), Color(red: 0.07, green: 0.08, blue: 0.14), Color(red: 0.98, green: 0.66, blue: 0.30))
            default: return (Color(red: 0.16, green: 0.20, blue: 0.34), Color(red: 0.22, green: 0.16, blue: 0.22), Color(red: 0.07, green: 0.08, blue: 0.14), Color(red: 0.94, green: 0.76, blue: 0.44))
            }
        case .halloween:
            switch idx {
            case 0: return (Color(red: 0.42, green: 0.16, blue: 0.08), Color(red: 0.20, green: 0.08, blue: 0.26), Color(red: 0.07, green: 0.05, blue: 0.10), Color(red: 0.98, green: 0.52, blue: 0.18))
            case 1: return (Color(red: 0.24, green: 0.08, blue: 0.32), Color(red: 0.32, green: 0.12, blue: 0.10), Color(red: 0.07, green: 0.05, blue: 0.10), Color(red: 0.78, green: 0.40, blue: 0.98))
            case 2: return (Color(red: 0.34, green: 0.12, blue: 0.12), Color(red: 0.14, green: 0.12, blue: 0.22), Color(red: 0.06, green: 0.06, blue: 0.09), Color(red: 0.96, green: 0.38, blue: 0.24))
            default: return (Color(red: 0.18, green: 0.12, blue: 0.28), Color(red: 0.28, green: 0.14, blue: 0.08), Color(red: 0.06, green: 0.05, blue: 0.09), Color(red: 0.98, green: 0.62, blue: 0.24))
            }
        case .newYearEve:
            switch idx {
            case 0: return (Color(red: 0.32, green: 0.22, blue: 0.10), Color(red: 0.12, green: 0.14, blue: 0.32), Color(red: 0.06, green: 0.07, blue: 0.13), Color(red: 0.98, green: 0.80, blue: 0.34))
            case 1: return (Color(red: 0.14, green: 0.16, blue: 0.38), Color(red: 0.28, green: 0.12, blue: 0.28), Color(red: 0.06, green: 0.06, blue: 0.13), Color(red: 0.98, green: 0.66, blue: 0.42))
            case 2: return (Color(red: 0.28, green: 0.14, blue: 0.30), Color(red: 0.24, green: 0.18, blue: 0.12), Color(red: 0.07, green: 0.06, blue: 0.11), Color(red: 0.96, green: 0.84, blue: 0.46))
            default: return (Color(red: 0.16, green: 0.20, blue: 0.34), Color(red: 0.26, green: 0.18, blue: 0.14), Color(red: 0.06, green: 0.07, blue: 0.12), Color(red: 0.72, green: 0.82, blue: 1.00))
            }
        case .spring:
            switch idx {
            case 0: return (Color(red: 0.38, green: 0.16, blue: 0.26), Color(red: 0.13, green: 0.24, blue: 0.22), Color(red: 0.08, green: 0.11, blue: 0.12), Color(red: 0.98, green: 0.60, blue: 0.74))
            case 1: return (Color(red: 0.14, green: 0.28, blue: 0.24), Color(red: 0.24, green: 0.18, blue: 0.26), Color(red: 0.07, green: 0.11, blue: 0.12), Color(red: 0.56, green: 0.88, blue: 0.72))
            case 2: return (Color(red: 0.32, green: 0.18, blue: 0.30), Color(red: 0.16, green: 0.22, blue: 0.28), Color(red: 0.08, green: 0.10, blue: 0.14), Color(red: 0.96, green: 0.68, blue: 0.82))
            default: return (Color(red: 0.20, green: 0.26, blue: 0.22), Color(red: 0.30, green: 0.18, blue: 0.22), Color(red: 0.08, green: 0.10, blue: 0.11), Color(red: 0.94, green: 0.74, blue: 0.60))
            }
        case .summer:
            switch idx {
            case 0: return (Color(red: 0.07, green: 0.32, blue: 0.42), Color(red: 0.08, green: 0.20, blue: 0.34), Color(red: 0.05, green: 0.10, blue: 0.18), Color(red: 0.28, green: 0.84, blue: 0.94))
            case 1: return (Color(red: 0.09, green: 0.28, blue: 0.46), Color(red: 0.16, green: 0.28, blue: 0.30), Color(red: 0.05, green: 0.10, blue: 0.17), Color(red: 0.98, green: 0.72, blue: 0.36))
            case 2: return (Color(red: 0.08, green: 0.34, blue: 0.36), Color(red: 0.10, green: 0.18, blue: 0.36), Color(red: 0.05, green: 0.09, blue: 0.16), Color(red: 0.40, green: 0.90, blue: 0.82))
            default: return (Color(red: 0.12, green: 0.24, blue: 0.44), Color(red: 0.28, green: 0.20, blue: 0.24), Color(red: 0.06, green: 0.09, blue: 0.16), Color(red: 0.98, green: 0.56, blue: 0.42))
            }
        case .autumn:
            switch idx {
            case 0: return (Color(red: 0.40, green: 0.18, blue: 0.10), Color(red: 0.24, green: 0.13, blue: 0.10), Color(red: 0.09, green: 0.06, blue: 0.06), Color(red: 0.96, green: 0.58, blue: 0.30))
            case 1: return (Color(red: 0.32, green: 0.20, blue: 0.10), Color(red: 0.20, green: 0.14, blue: 0.16), Color(red: 0.08, green: 0.06, blue: 0.07), Color(red: 0.96, green: 0.74, blue: 0.40))
            case 2: return (Color(red: 0.36, green: 0.14, blue: 0.14), Color(red: 0.22, green: 0.15, blue: 0.10), Color(red: 0.09, green: 0.06, blue: 0.06), Color(red: 0.94, green: 0.48, blue: 0.34))
            default: return (Color(red: 0.26, green: 0.16, blue: 0.12), Color(red: 0.16, green: 0.16, blue: 0.22), Color(red: 0.07, green: 0.06, blue: 0.08), Color(red: 0.92, green: 0.64, blue: 0.38))
            }
        case .winter:
            switch idx {
            case 0: return (Color(red: 0.12, green: 0.22, blue: 0.38), Color(red: 0.11, green: 0.16, blue: 0.28), Color(red: 0.06, green: 0.08, blue: 0.14), Color(red: 0.56, green: 0.78, blue: 1.00))
            case 1: return (Color(red: 0.16, green: 0.20, blue: 0.34), Color(red: 0.22, green: 0.14, blue: 0.24), Color(red: 0.06, green: 0.07, blue: 0.13), Color(red: 0.76, green: 0.84, blue: 1.00))
            case 2: return (Color(red: 0.10, green: 0.24, blue: 0.32), Color(red: 0.12, green: 0.16, blue: 0.26), Color(red: 0.05, green: 0.08, blue: 0.13), Color(red: 0.48, green: 0.84, blue: 0.94))
            default: return (Color(red: 0.18, green: 0.22, blue: 0.32), Color(red: 0.14, green: 0.14, blue: 0.22), Color(red: 0.06, green: 0.07, blue: 0.12), Color(red: 0.82, green: 0.78, blue: 0.96))
            }
        }
    }

    /// Short English editorial micro-kicker printed discreetly on the poster cover.
    var editorialKicker: String {
        switch self {
        case .springFestival: return "LUNAR NEW YEAR"
        case .valentinesDay: return "ROMANCE EDITION"
        case .graduationSeason: return "YOUTH & MEMORIES"
        case .qixiFestival: return "STARLIT LOVE"
        case .midAutumnFestival: return "MOONLIGHT SESSIONS"
        case .halloween: return "MIDNIGHT EDITION"
        case .christmas: return "WINTER HOLIDAY"
        case .newYearEve: return "COUNTDOWN MIX"
        case .spring: return "SPRING EDITORIAL"
        case .summer: return "SUMMER EDITORIAL"
        case .autumn: return "AUTUMN EDITORIAL"
        case .winter: return "WINTER EDITORIAL"
        }
    }

    /// Curated Traditional Chinese (or English) poster titles per variant so cards never stamp raw
    /// Simplified Chinese or cluttered YouTube playlist names directly onto the poster artwork.
    func editorialPosterLabel(variant: Int, rawTitle: String) -> String {
        let zh = LanguageBundle.isTraditionalChinese
        let curated: [String]
        switch self {
        case .christmas:
            curated = zh
                ? ["聖誕冬日氛圍", "平安夜爵士微光", "冬日暖心經典", "雪夜爐火情歌", "聖誕派對金曲", "冬日清晨咖啡"]
                : ["Christmas Warmth", "Winter Night Jazz", "Holiday Classics", "Fireside Ballads", "Festive Party", "Snowy Morning"]
        case .springFestival:
            curated = zh
                ? ["新春賀歲精選", "團圓歡聚金曲", "年節喜氣旋律", "迎春開運派對", "春節經典回顧", "暖冬走春歌單"]
                : ["Lunar New Year", "Festive Classics", "Spring Celebration", "Family Gathering", "Golden Hits", "New Year Vibes"]
        case .valentinesDay:
            curated = zh
                ? ["情人節浪漫特輯", "微醺約會夜色", "心動告白情歌", "甜蜜雙人時光", "深夜柔情旋律", "永恆愛戀經典"]
                : ["Valentine's Romance", "Date Night Glow", "Sweet Confessions", "Love Ballads", "Midnight Slow Jam", "Timeless Love"]
        case .graduationSeason:
            curated = zh
                ? ["畢業季青春回憶", "鳳凰花開之歌", "致敬年少時光", "啟程夢想旋律", "校園民謠精選", "仲夏告別紀念"]
                : ["Graduation Memories", "Youth Anthems", "Golden Days", "New Horizons", "Campus Acoustic", "Forever Young"]
        case .qixiFestival:
            curated = zh
                ? ["七夕情歌精選", "銀河星夜浪漫", "華語心動抒情", "夏夜微風戀曲", "溫柔告白歌單", "月下情話精選"]
                : ["Qixi Starlight", "Romantic Ballads", "Summer Night Love", "Sweet Serenade", "Dreamy Duets", "Under The Stars"]
        case .midAutumnFestival:
            curated = zh
                ? ["中秋月夜好時光", "花好月圓金曲", "秋夜烤肉派對", "月光微醺抒情", "團圓經典華語", "星月夜色民謠"]
                : ["Mid-Autumn Glow", "Moonlight Classics", "Autumn Gathering", "Acoustic Night", "Golden Moon", "Cozy Evening"]
        case .halloween:
            curated = zh
                ? ["萬聖節暗夜派對", "午夜暗黑節拍", "魅影電子律動", "狂歡變裝之夜", "神秘哥德流行", "夜行派對精選"]
                : ["Halloween Party", "Midnight Grooves", "Dark Pop Beats", "Spooky Classics", "After Dark Mix", "Haunted Vibes"]
        case .newYearEve:
            curated = zh
                ? ["跨年倒數派對", "年度必聽金曲", "高能狂歡舞曲", "煙火之夜精選", "微醺跨年倒數", "迎接新年序曲"]
                : ["New Year's Eve", "Year-End Anthems", "Countdown Dance", "Firework Nights", "Champagne Lounge", "Fresh Start"]
        case .spring:
            curated = zh
                ? ["春日輕快旋律", "晨光清新民謠", "花季微風流行", "午後咖啡輕聽", "春日漫步歌單", "舒心獨立精選"]
                : ["Spring Breeze", "Morning Acoustic", "Blossom Pop", "Cafe Afternoon", "Sunny Stroll", "Fresh Indie"]
        case .summer:
            curated = zh
                ? ["盛夏清涼歌單", "海風夏日律動", "陽光公路旅行", "仲夏微醺派對", "藍天清爽流行", "夏夜星光抒情"]
                : ["Summer Vibes", "Coastal Grooves", "Road Trip Sun", "Poolside Beats", "Ocean Breeze", "Warm Summer Night"]
        case .autumn:
            curated = zh
                ? ["秋日微風抒情", "楓葉木吉他集", "城市秋夜漫步", "暖心咖啡爵士", "微涼午後獨白", "入秋獨立民謠"]
                : ["Autumn Acoustic", "Maple & Guitar", "City Dusk Walk", "Warm Cafe Jazz", "Crisp Afternoon", "Indie Folk Chill"]
        case .winter:
            curated = zh
                ? ["冬日暖心精選", "療癒鋼琴夜曲", "寒冬壁爐爵士", "深夜溫柔抒情", "冬晨熱可可", "靜謐雪夜純音"]
                : ["Cozy Winter", "Warm Piano Nights", "Fireside Jazz", "Soft Winter Ballads", "Morning Cocoa", "Quiet Snowfall"]
        }
        return curated[abs(variant) % curated.count]
    }

    /// Primary & fallback YouTube Music playlist search queries for each festival / season.
    var searchQueries: [String] {
        let extra: String
        switch self {
        case .springFestival: extra = "Lunar New Year lo-fi beats"
        case .valentinesDay: extra = "Valentine slow R&B duets"
        case .graduationSeason: extra = "Graduation indie road trip"
        case .qixiFestival: extra = "七夕 城市夜景 R&B"
        case .midAutumnFestival: extra = "月光 爵士 Bossa Nova"
        case .halloween: extra = "Halloween synthwave midnight drive"
        case .christmas: extra = "Christmas soul R&B fireplace"
        case .newYearEve: extra = "New Year sunrise acoustic"
        case .spring: extra = "Spring garden bossa nova"
        case .summer: extra = "Summer sunset city pop"
        case .autumn: extra = "Autumn rainy cafe jazz"
        case .winter: extra = "Winter night piano lo-fi"
        }
        return baseQueries + [extra]
    }

    private var baseQueries: [String] {
        let zh = LanguageBundle.isTraditionalChinese
        switch self {
        case .springFestival:
            return zh
                ? ["新年快樂 賀歲歌曲 歌單", "春節 過年 必聽 華語流行"]
                : ["Chinese New Year songs playlist", "Lunar New Year festive music"]
        case .valentinesDay:
            return zh
                ? ["情人節 浪漫情歌 歌單", "Valentine's Day romantic love songs"]
                : ["Valentine's Day love songs playlist", "Romantic date night hits"]
        case .graduationSeason:
            return zh
                ? ["畢業歌 青春回憶 華語 歌單", "畢業季 必聽 經典歌曲"]
                : ["Graduation songs playlist", "Nostalgic youth anthems"]
        case .qixiFestival:
            return zh
                ? ["七夕 浪漫華語情歌 歌單", "七夕情人節 心動情歌精選"]
                : ["Romantic Chinese love songs", "Starry night love ballads"]
        case .midAutumnFestival:
            return zh
                ? ["中秋節 賞月 抒情歌單", "中秋烤肉 華語經典派對"]
                : ["Mid-Autumn Festival moonlight songs", "Autumn night chill acoustic"]
        case .halloween:
            return zh
                ? ["萬聖節 派對 音樂 歌單", "Halloween party hits playlist"]
                : ["Halloween party hits playlist", "Spooky dark pop vibes"]
        case .christmas:
            return zh
                ? ["聖誕節 必聽經典 歌單", "Christmas hits cozy winter jazz"]
                : ["Christmas classics hits playlist", "Cozy Christmas winter jazz"]
        case .newYearEve:
            return zh
                ? ["跨年派對 嗨歌 必聽 歌單", "New Year's Eve party countdown hits"]
                : ["New Year's Eve party hits playlist", "Countdown dance party anthems"]
        case .spring:
            return zh
                ? ["春天 輕快 華語流行 歌單", "Spring chill acoustic pop"]
                : ["Spring vibes chill pop playlist", "Fresh acoustic morning"]
        case .summer:
            return zh
                ? ["夏日 清涼 海邊 華語歌單", "Summer hits beach vibes"]
                : ["Summer hits beach vibes playlist", "Upbeat summer pop"]
        case .autumn:
            return zh
                ? ["秋天 微風 抒情 華語歌單", "Autumn chill acoustic ballads"]
                : ["Autumn chill acoustic playlist", "Cozy fall indie folk"]
        case .winter:
            return zh
                ? ["冬天 暖心 抒情 華語歌單", "Winter cozy chill ballads"]
                : ["Cozy winter ballads playlist", "Warm winter acoustic chill"]
        }
    }
}

/// Resolves the active ``SeasonalTheme`` for any date using both Gregorian and Chinese calendars.
enum SeasonalDateResolver {
    static func resolve(for date: Date = Date(), timeZone: TimeZone = .current) -> SeasonalTheme {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = timeZone
        let g = gregorian.dateComponents([.month, .day], from: date)
        let gMonth = g.month ?? 1
        let gDay = g.day ?? 1

        var chinese = Calendar(identifier: .chinese)
        chinese.timeZone = timeZone
        let c = chinese.dateComponents([.month, .day, .isLeapMonth], from: date)
        let cMonth = c.month ?? 1
        let cDay = c.day ?? 1
        let cLeap = c.isLeapMonth ?? false

        // Peak precedence: if Valentine's peak (Feb 13-14) overlaps late CNY (Lunar 1/7-1/15),
        // honour Valentine's Day; during CNY core days (12/28-1/6), Spring Festival leads.
        let isSpringFestivalCore = !cLeap && ((cMonth == 12 && cDay >= 28) || (cMonth == 1 && cDay <= 6))
        let isSpringFestivalWindow = !cLeap && ((cMonth == 12 && cDay >= 23) || (cMonth == 1 && cDay <= 15))
        let isValentinePeak = gMonth == 2 && (13...14).contains(gDay)
        let isValentineWindow = gMonth == 2 && (8...15).contains(gDay)

        if isSpringFestivalCore { return .springFestival }
        if isValentinePeak { return .valentinesDay }
        if isSpringFestivalWindow { return .springFestival }
        if isValentineWindow { return .valentinesDay }

        // Lunar Qixi (7/1 - 7/8) & Mid-Autumn (8/8 - 8/17)
        if !cLeap && cMonth == 7 && (1...8).contains(cDay) { return .qixiFestival }
        if !cLeap && cMonth == 8 && (8...17).contains(cDay) { return .midAutumnFestival }

        // Gregorian Graduation (5/20 - 6/30), Halloween (10/22 - 11/1), Christmas (12/10 - 12/26), New Year (12/27 - 1/3)
        if (gMonth == 5 && gDay >= 20) || (gMonth == 6 && gDay <= 30) { return .graduationSeason }
        if (gMonth == 10 && gDay >= 22) || (gMonth == 11 && gDay == 1) { return .halloween }
        if gMonth == 12 && (10...26).contains(gDay) { return .christmas }
        if (gMonth == 12 && gDay >= 27) || (gMonth == 1 && gDay <= 3) { return .newYearEve }

        // Seasonal fallback (Gregorian meteorological seasons)
        switch gMonth {
        case 3...5: return .spring
        case 6...8: return .summer
        case 9...11: return .autumn
        default: return .winter
        }
    }

    static func dayKey(for date: Date = Date(), timeZone: TimeZone = .current) -> String {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = timeZone
        let c = gregorian.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 2026, c.month ?? 1, c.day ?? 1)
    }
}

/// Metadata describing an editorial seasonal poster cover for one playlist on the Home seasonal
/// shelf and its detail page header (never applied to ordinary albums, Recents, or custom playlists).
struct SeasonalPosterDescriptor: Hashable, Sendable {
    let theme: SeasonalTheme
    let variantIndex: Int
    let posterTitle: String
    let backdropArtworkURL: String?
}

/// Persisted daily cache + fetcher for the Home "節慶與季節應景歌單" section.
/// Updates at most once per calendar day (or on explicit pull-to-refresh) so switching tabs back to
/// Home never triggers redundant YouTube Music searches.
@MainActor
@Observable
final class SeasonalPlaylistStore {
    static let shared = SeasonalPlaylistStore()

    private struct CachePayload: Codable, Sendable {
        let dayKey: String
        let theme: SeasonalTheme
        let languageTag: String
        let preferMusicOnly: Bool
        let items: [ShelfItem]
        let fetchedAt: Date
    }

    private(set) var theme: SeasonalTheme = SeasonalDateResolver.resolve()
    private(set) var items: [ShelfItem] = []
    private(set) var isLoading = false

    @ObservationIgnored private var cachedDayKey: String?
    @ObservationIgnored private var cachedLanguageTag: String?
    @ObservationIgnored private var cachedPreferMusicOnly: Bool?
    @ObservationIgnored private var activeTask: Task<Void, Never>?
    @ObservationIgnored private var restoreTask: Task<Void, Never>?
    @ObservationIgnored private static let diskQueue = DispatchQueue(label: "com.music.bitchord.seasonal.disk", qos: .utility)

    private init() {
        restoreTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.restoreFromDisk()
            self.restoreTask = nil
        }
    }

    /// Returns the editorial poster descriptor if `browseId` belongs to the currently active Home
    /// seasonal/festival shelf; returns `nil` for all ordinary albums, Recents, and custom playlists.
    func posterDescriptor(for browseId: String) -> SeasonalPosterDescriptor? {
        guard let index = items.firstIndex(where: { $0.browseId == browseId }) else { return nil }
        let item = items[index]
        return SeasonalPosterDescriptor(
            theme: theme,
            variantIndex: index,
            posterTitle: theme.editorialPosterLabel(variant: index, rawTitle: item.title),
            backdropArtworkURL: item.thumbnailUrl
        )
    }

    /// Converts any Simplified Chinese playlist title returned by YouTube into Traditional Chinese
    /// when the app UI is in Traditional Chinese.
    nonisolated static func displayTitle(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, LanguageBundle.isTraditionalChinese else { return trimmed }
        return trimmed.applyingTransform(.init("Hans-Hant"), reverse: false) ?? trimmed
    }

    func loadIfNeeded(
        repository: YTMusicRepository,
        preferMusicOnly: Bool? = nil,
        force: Bool = false
    ) async {
        let preferMusicOnly = preferMusicOnly ?? AppSettings.shared.preferMusicOnly
        let now = Date()
        let currentTheme = SeasonalDateResolver.resolve(for: now)
        let todayKey = SeasonalDateResolver.dayKey(for: now)
        let langTag = LanguageBundle.isTraditionalChinese ? "zh-TW" : LanguageBundle.locale.identifier

        if theme != currentTheme {
            theme = currentTheme
        }

        // Hit fresh daily cache in memory (or restore from disk first).
        if !force {
            await restoreTask?.value
            if cachedDayKey == todayKey, cachedLanguageTag == langTag, cachedPreferMusicOnly == preferMusicOnly, !items.isEmpty {
                return
            }
            if items.isEmpty {
                await restoreFromDisk()
                if cachedDayKey == todayKey, cachedLanguageTag == langTag, cachedPreferMusicOnly == preferMusicOnly, theme == currentTheme, !items.isEmpty {
                    return
                }
            }
        }

        if let existing = activeTask {
            await existing.value
            return
        }

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            self.isLoading = self.items.isEmpty
            defer {
                self.isLoading = false
                self.activeTask = nil
            }
            let queries = currentTheme.searchQueries
            let fetched = await Self.fetchItems(queries: queries, preferMusicOnly: preferMusicOnly, repository: repository)
            guard !Task.isCancelled else { return }
            if !fetched.isEmpty {
                self.theme = currentTheme
                self.items = fetched
                self.cachedDayKey = todayKey
                self.cachedLanguageTag = langTag
                self.cachedPreferMusicOnly = preferMusicOnly
                self.persistToDisk(CachePayload(
                    dayKey: todayKey,
                    theme: currentTheme,
                    languageTag: langTag,
                    preferMusicOnly: preferMusicOnly,
                    items: fetched,
                    fetchedAt: now
                ))
            } else if self.cachedDayKey != todayKey, self.theme != currentTheme {
                // Theme rolled over and network failed: avoid showing stale content from a different festival.
                self.items = []
            }
        }
        activeTask = task
        await task.value
    }

    private nonisolated static func fetchItems(
        queries: [String],
        preferMusicOnly: Bool,
        repository: YTMusicRepository
    ) async -> [ShelfItem] {
        var collected: [ShelfItem] = []
        var seen: Set<String> = []

        func looksLikeVideoPlaylist(_ title: String) -> Bool {
            let low = title.lowercased()
            return low.contains("music video")
                || low.contains(" mv")
                || low.contains("[mv]")
                || low.contains("(mv)")
                || low.contains("影片")
                || low.contains("音樂錄影帶")
        }

        func append(_ item: ShelfItem) {
            guard item.browseId != nil || item.videoId != nil else { return }
            let key = item.browseId.map { "b:\($0)" } ?? item.videoId.map { "v:\($0)" } ?? item.title.lowercased()
            if seen.insert(key).inserted {
                collected.append(item)
            }
        }

        // Round-robin so even a very popular query cannot fill the whole shelf.
        var groups: [[ShelfItem]] = []
        for query in queries {
            guard !Task.isCancelled else { return [] }
            guard let results = try? await repository.search(query: query, filter: .playlists) else { continue }
            var group: [ShelfItem] = []
            for row in results {
                guard case .browse(let browse) = row,
                      browse.type == .playlist || browse.browseId.hasPrefix("VL") else { continue }
                if preferMusicOnly && looksLikeVideoPlaylist(browse.title) { continue }
                group.append(ShelfItem(title: browse.title, subtitle: browse.subtitle,
                                       thumbnailUrl: browse.thumbnailUrl, videoId: nil, browseId: browse.browseId))
                if group.count == 12 { break }
            }
            groups.append(group)
        }
        for rank in 0..<12 {
            for group in groups where rank < group.count && collected.count < 12 {
                append(group[rank])
            }
        }

        // 2. Fallback to songs/mixed results if playlist search returned too few items.
        if collected.count < 4, let primaryQuery = queries.first {
            if let mixed = try? await repository.search(query: primaryQuery, filter: .all) {
                for row in mixed {
                    switch row {
                    case .browse(let browse) where browse.type == .playlist || browse.type == .album:
                        append(ShelfItem(
                            title: browse.title,
                            subtitle: browse.subtitle,
                            thumbnailUrl: browse.thumbnailUrl,
                            videoId: nil,
                            browseId: browse.browseId
                        ))
                    case .topTrack(let song), .track(let song) where !song.isVideo:
                        append(ShelfItem(
                            title: song.title,
                            subtitle: song.artist,
                            thumbnailUrl: song.thumbnailUrl,
                            videoId: song.videoId,
                            browseId: nil
                        ))
                    default:
                        break
                    }
                    if collected.count >= 12 { break }
                }
            }
        }

        return Array(collected.prefix(12))
    }

    // MARK: - Disk cache

    private nonisolated static var cacheFileURL: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("bitchord_seasonal_playlists_v3.json")
    }

    private func restoreFromDisk() async {
        let url = Self.cacheFileURL
        let payload = await Task.detached(priority: .userInitiated) { () -> CachePayload? in
            guard let url,
                  let data = try? Data(contentsOf: url),
                  let decoded = try? JSONDecoder().decode(CachePayload.self, from: data) else {
                return nil
            }
            return decoded
        }.value
        guard items.isEmpty, let payload else { return }
        let currentTheme = SeasonalDateResolver.resolve()
        let currentLang = LanguageBundle.isTraditionalChinese ? "zh-TW" : LanguageBundle.locale.identifier
        guard payload.theme == currentTheme, payload.languageTag == currentLang, !payload.items.isEmpty else {
            return
        }
        theme = payload.theme
        items = payload.items
        cachedDayKey = payload.dayKey
        cachedLanguageTag = payload.languageTag
        cachedPreferMusicOnly = payload.preferMusicOnly
    }

    private func persistToDisk(_ payload: CachePayload) {
        guard let url = Self.cacheFileURL else { return }
        Self.diskQueue.async {
            guard let data = try? JSONEncoder().encode(payload) else { return }
            try? data.write(to: url, options: .atomic)
        }
    }
}

/// Reusable Apple Music / Spotify–styled editorial poster cover for seasonal & festival playlists.
/// Combines a theme-coordinated multi-layer dark gradient, subtle ambient glows, minimalist ring
/// texture, optional low-opacity blurred backdrop artwork (12% opacity) for atmospheric depth, and
/// crisp SF Symbol + Traditional Chinese / English typography.
struct SeasonalEditorialPosterView: View {
    let descriptor: SeasonalPosterDescriptor
    var cornerRadius: CGFloat = 12
    var isHeader: Bool = false

    var body: some View {
        let palette = descriptor.theme.posterPalette(variant: descriptor.variantIndex)
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let angleSeed = abs(descriptor.variantIndex) % 4
        let startPoint: UnitPoint = angleSeed.isMultiple(of: 2) ? .topLeading : .topTrailing
        let endPoint: UnitPoint = angleSeed.isMultiple(of: 2) ? .bottomTrailing : .bottomLeading

        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height)
            let isCompact = side < 190
            ZStack {
                // 1. Multi-layer coordinated dark gradient base
                LinearGradient(
                    stops: [
                        .init(color: palette.top, location: 0.0),
                        .init(color: palette.mid, location: 0.56),
                        .init(color: palette.bottom, location: 1.0),
                    ],
                    startPoint: startPoint,
                    endPoint: endPoint
                )

                // 2. Subtle atmospheric blurred cover wash (12% opacity) so the messy 4-tile grid
                // never reads through while adding gentle photographic depth.
                if let backdrop = descriptor.backdropArtworkURL {
                    ArtworkImage(backdrop, pixels: ArtworkSize.row, cornerRadius: 0)
                        .frame(width: geo.size.width, height: geo.size.height)
                        .scaleEffect(1.18)
                        .blur(radius: isHeader ? 26 : 16)
                        .opacity(0.13)
                        .blendMode(.plusLighter)
                        .allowsHitTesting(false)
                }

                // 3. Soft radial specular glows
                RadialGradient(
                    colors: [palette.glow.opacity(0.42), palette.glow.opacity(0.10), .clear],
                    center: angleSeed < 2 ? UnitPoint(x: 0.84, y: 0.16) : UnitPoint(x: 0.18, y: 0.20),
                    startRadius: 2,
                    endRadius: side * 0.85
                )
                RadialGradient(
                    colors: [palette.top.opacity(0.55), .clear],
                    center: UnitPoint(x: 0.15, y: 0.92),
                    startRadius: 4,
                    endRadius: side * 0.78
                )

                if !isHeader {
                    Image(systemName: [descriptor.theme.symbolName, "moon.stars.fill", "music.note.list"][descriptor.variantIndex % 3])
                        .font(.system(size: side * 0.36, weight: .light))
                        .foregroundStyle(palette.glow.opacity(0.34))
                        .rotationEffect(.degrees(angleSeed.isMultiple(of: 2) ? -12 : 12))
                        .accessibilityHidden(true)
                }

                // 4. Minimalist geometric editorial rings & diagonal sheen
                Circle()
                    .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
                    .frame(width: side * 0.92, height: side * 0.92)
                    .offset(x: side * 0.34, y: -side * 0.30)
                Circle()
                    .strokeBorder(Color.white.opacity(0.05), lineWidth: 0.75)
                    .frame(width: side * 0.62, height: side * 0.62)
                    .offset(x: side * 0.34, y: -side * 0.30)

                LinearGradient(
                    colors: [Color.white.opacity(0.10), .clear, Color.black.opacity(0.28)],
                    startPoint: .top,
                    endPoint: .bottom
                )

                // 5. Editorial symbol & typography (hidden in tall portrait detail header because
                // AlbumPlaylistScreen renders its own large title & action buttons over the bottom)
                if isHeader {
                    VStack(spacing: 10) {
                        ZStack {
                            Circle()
                                .fill(Color.white.opacity(0.12))
                                .frame(width: 64, height: 64)
                            Circle()
                                .strokeBorder(Color.white.opacity(0.22), lineWidth: 0.75)
                                .frame(width: 64, height: 64)
                            Image(systemName: descriptor.theme.symbolName)
                                .font(.system(size: 28, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.95))
                        }
                        Text(descriptor.theme.editorialKicker)
                            .font(.system(size: 11, weight: .bold))
                            .tracking(1.6)
                            .foregroundStyle(.white.opacity(0.76))
                    }
                    .offset(y: -26)
                } else {
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(alignment: .top) {
                            HStack(spacing: 4) {
                                Image(systemName: descriptor.theme.symbolName)
                                    .font(.system(size: isCompact ? 9 : 11, weight: .bold))
                                Text(descriptor.theme.badgeText)
                                    .font(.system(size: isCompact ? 9.5 : 11, weight: .bold))
                                    .lineLimit(1)
                            }
                            .foregroundStyle(.white.opacity(0.94))
                            .padding(.horizontal, isCompact ? 7 : 9)
                            .padding(.vertical, isCompact ? 3 : 4)
                            .background(.white.opacity(0.15), in: Capsule(style: .continuous))
                            .overlay(Capsule(style: .continuous).strokeBorder(.white.opacity(0.16), lineWidth: 0.5))

                            Spacer(minLength: 4)

                            Image(systemName: descriptor.theme.symbolName)
                                .font(.system(size: isCompact ? 15 : 20, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.86))
                                .frame(width: isCompact ? 28 : 36, height: isCompact ? 28 : 36)
                                .background(.white.opacity(0.11), in: Circle())
                        }

                        Spacer(minLength: 6)

                        Text(descriptor.theme.editorialKicker)
                            .font(.system(size: isCompact ? 8.5 : 10, weight: .bold))
                            .tracking(1.2)
                            .foregroundStyle(.white.opacity(0.70))
                            .lineLimit(1)
                            .padding(.bottom, 3)

                        Text(descriptor.posterTitle)
                            .font(.system(size: isCompact ? 16 : 21, weight: .heavy, design: .rounded))
                            .foregroundStyle(.white)
                            .lineLimit(2)
                            .minimumScaleFactor(0.85)
                            .shadow(color: .black.opacity(0.28), radius: 4, y: 1)
                    }
                    .padding(isCompact ? 12 : 16)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
        }
        .clipShape(shape)
        .overlay {
            if cornerRadius > 0 {
                shape.strokeBorder(Color.white.opacity(0.12), lineWidth: 0.6)
            }
        }
        .drawingGroup()
    }
}

/// One card on the Home seasonal/festival shelf using ``SeasonalEditorialPosterView`` instead of
/// YouTube Music's raw 4-tile playlist mosaic.
private struct SeasonalPlaylistCard: View {
    let theme: SeasonalTheme
    let item: ShelfItem
    let variantIndex: Int

    var body: some View {
        let descriptor = SeasonalPosterDescriptor(
            theme: theme,
            variantIndex: variantIndex,
            posterTitle: theme.editorialPosterLabel(variant: variantIndex, rawTitle: item.title),
            backdropArtworkURL: item.thumbnailUrl
        )
        VStack(alignment: .leading, spacing: 0) {
            SeasonalEditorialPosterView(descriptor: descriptor, cornerRadius: 12, isHeader: false)
                .frame(width: BrowseMetrics.shelfCardWidth, height: BrowseMetrics.shelfCardWidth)
                .shadow(color: .black.opacity(0.24), radius: 8, y: 4)
            Text(SeasonalPlaylistStore.displayTitle(item.title))
                .font(BrowseFont.title)
                .foregroundStyle(.primary)
                .lineLimit(1)
                .padding(.top, 10)
            Text(ShelfLocalization.cardSubtitle(item.subtitle))
                .font(BrowseFont.body)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(width: BrowseMetrics.shelfCardWidth, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("shelfCard")
    }
}

/// OLED-friendly dark Apple Music–styled seasonal & festival shelf rendered directly below
/// Home's "專輯和單曲" section.
struct SeasonalPlaylistShelfView: View {
    let theme: SeasonalTheme
    let items: [ShelfItem]
    let isLoading: Bool
    let onOpen: (ShelfItem) -> Void
    var onMenu: ((ShelfItem) -> Void)?

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if !items.isEmpty || isLoading {
            VStack(alignment: .leading, spacing: 0) {
                header
                if items.isEmpty && isLoading {
                    ShelfCardsSkeleton()
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        let entries = stableEntries(from: items)
                        LazyHStack(alignment: .top, spacing: BrowseMetrics.cardSpacing) {
                            ForEach(entries) { entry in
                                SeasonalPlaylistCard(theme: theme, item: entry.item, variantIndex: entry.index)
                                    .cardGestures(item: entry.item, onOpen: onOpen, onMenu: onMenu)
                                    .prefetchingCovers(after: entry.index, in: items, ahead: 6, pixels: ArtworkSize.row) { [$0.thumbnailUrl] }
                            }
                        }
                        .padding(.horizontal, BrowseMetrics.gutter)
                    }
                    .scrollClipDisabled()
                }
            }
            .padding(.bottom, BrowseMetrics.shelfBottom)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("home.seasonalShelf")
        }
    }

    private struct CardEntry: Identifiable {
        let id: String
        let index: Int
        let item: ShelfItem
    }

    private func stableEntries(from items: [ShelfItem]) -> [CardEntry] {
        var counts: [String: Int] = [:]
        return items.enumerated().map { index, item in
            let base = item.browseId ?? item.videoId ?? "\(item.title)|\(item.subtitle)"
            let occ = counts[base, default: 0]
            counts[base] = occ + 1
            return CardEntry(id: occ == 0 ? base : "\(base)#\(occ)", index: index, item: item)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                HStack(spacing: 4) {
                    Image(systemName: theme.symbolName)
                        .font(.system(size: 10, weight: .bold))
                    Text(theme.badgeText)
                        .font(.system(size: 11, weight: .bold))
                }
                .foregroundStyle(theme.accentColor)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(
                    Capsule(style: .continuous)
                        .fill(theme.accentColor.opacity(colorScheme == .dark ? 0.16 : 0.12))
                )
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(theme.accentColor.opacity(0.28), lineWidth: 0.5)
                )
            }

            Text(theme.localizedTitle)
                .font(BrowseFont.headline)
                .foregroundStyle(.primary)
                .lineLimit(2)
                .accessibilityAddTraits(.isHeader)

            Text(theme.localizedSubtitle)
                .font(BrowseFont.body)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, BrowseMetrics.gutter)
        .padding(.top, 10)
        .padding(.bottom, 10)
    }
}
