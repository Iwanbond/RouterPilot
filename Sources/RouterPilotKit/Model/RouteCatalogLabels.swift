import Foundation

/// Human titles for published list files. Country and product names are display
/// labels for those files. They are not used in routing status copy.
enum RouteCatalogLabels {
    static func listTitle(_ fileName: String) -> String {
        if fileName.hasPrefix("svc-") {
            return service(String(fileName.dropFirst(4)))
        }
        if fileName.hasPrefix("names-") {
            return category(String(fileName.dropFirst(6)))
        }
        if let code = subnetCode(fileName) {
            return countryName(code)
        }
        return fileName
    }

    /// Country title in the app language. The letter index uses the first
    /// letter of this title, so an English app groups countries by A–Z.
    private static func countryName(_ code: String) -> String {
        let region = code == "uk" ? "gb" : code
        if RouterPilotLocalization.isEnglish {
            if let name = Locale(identifier: "en").localizedString(forRegionCode: region) {
                return name
            }
            return "Subnets \(code.uppercased())"
        }
        return countries[code] ?? "Подсети \(code.uppercased())"
    }

    /// Letter bucket. An unnamed subnet file is grouped by its code, so unknown
    /// files do not all land on one letter.
    static func sectionLetter(fileName: String, displayTitle: String) -> String {
        if let code = subnetCode(fileName), countries[code] == nil {
            return String(code.prefix(1)).uppercased()
        }
        return displayTitle.first.map { String($0).uppercased() } ?? "#"
    }

    static func subnetCode(_ fileName: String) -> String? {
        guard !fileName.hasPrefix("svc-"), !fileName.hasPrefix("names-") else { return nil }
        let base = fileName.hasSuffix(".zone") ? String(fileName.dropLast(5)) : fileName
        let code = base.hasSuffix("-aggregated") ? String(base.dropLast("-aggregated".count)) : base
        guard code.count == 2, code.allSatisfy({ $0.isLetter }) else { return nil }
        return code.lowercased()
    }

    private static func service(_ stem: String) -> String {
        if let known = brands[stem.lowercased()] { return known }
        return pretty(stem)
    }

    private static func category(_ name: String) -> String {
        if let known = brands[name.lowercased()] { return known }
        return pretty(name)
    }

    private static func pretty(_ raw: String) -> String {
        raw.replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
            .split(separator: " ")
            .map { part in
                let word = String(part)
                guard let first = word.first else { return word }
                return first.uppercased() + word.dropFirst()
            }
            .joined(separator: " ")
    }

    private static let brands: [String: String] = [
        "amazon": "Amazon",
        "apple": "Apple",
        "cloudflare": "Cloudflare",
        "discord": "Discord",
        "epicgames": "Epic Games",
        "facebook": "Facebook",
        "github": "GitHub",
        "google": "Google",
        "instagram": "Instagram",
        "meta": "Meta",
        "microsoft": "Microsoft",
        "netflix": "Netflix",
        "nintendo": "Nintendo",
        "openai": "OpenAI",
        "playstation": "PlayStation",
        "reddit": "Reddit",
        "roblox": "Roblox",
        "skype": "Skype",
        "spotify": "Spotify",
        "steam": "Steam",
        "telegram": "Telegram",
        "tiktok": "TikTok",
        "twitch": "Twitch",
        "twitter": "Twitter",
        "vk": "VK",
        "whatsapp": "WhatsApp",
        "wikipedia": "Wikipedia",
        "xbox": "Xbox",
        "yandex": "Yandex",
        "youtube": "YouTube",
        "zoom": "Zoom",
    ]

    private static let countries: [String: String] = [
        "ad": "Андорра", "ae": "ОАЭ", "af": "Афганистан", "ag": "Антигуа и Барбуда", "al": "Албания",
        "am": "Армения", "ao": "Ангола", "ar": "Аргентина", "at": "Австрия", "au": "Австралия",
        "az": "Азербайджан", "ba": "Босния и Герцеговина", "bb": "Барбадос", "bd": "Бангладеш",
        "be": "Бельгия", "bf": "Буркина-Фасо", "bg": "Болгария", "bh": "Бахрейн", "bi": "Бурунди",
        "bj": "Бенин", "bn": "Бруней", "bo": "Боливия", "br": "Бразилия", "bs": "Багамы",
        "bt": "Бутан", "bw": "Ботсвана", "by": "Беларусь", "bz": "Белиз", "ca": "Канада",
        "cd": "Демократическая Республика Конго", "cf": "Центральная Африка", "cg": "Конго",
        "ch": "Швейцария", "ci": "Кот-д’Ивуар", "cl": "Чили", "cm": "Камерун", "cn": "Китай",
        "co": "Колумбия", "cr": "Коста-Рика", "cu": "Куба", "cv": "Кабо-Верде", "cy": "Кипр",
        "cz": "Чехия", "de": "Германия", "dj": "Джибути", "dk": "Дания", "dm": "Доминика",
        "do": "Доминикана", "dz": "Алжир", "ec": "Эквадор", "ee": "Эстония", "eg": "Египет",
        "er": "Эритрея", "es": "Испания", "et": "Эфиопия", "fi": "Финляндия", "fj": "Фиджи",
        "fr": "Франция", "ga": "Габон", "gb": "Великобритания", "gd": "Гренада", "ge": "Грузия",
        "gh": "Гана", "gm": "Гамбия", "gn": "Гвинея", "gr": "Греция", "gt": "Гватемала",
        "gy": "Гайана", "hk": "Гонконг", "hn": "Гондурас", "hr": "Хорватия", "ht": "Гаити",
        "hu": "Венгрия", "id": "Индонезия", "ie": "Ирландия", "il": "Израиль", "in": "Индия",
        "iq": "Ирак", "ir": "Иран", "is": "Исландия", "it": "Италия", "jm": "Ямайка",
        "jo": "Иордания", "jp": "Япония", "ke": "Кения", "kg": "Кыргызстан", "kh": "Камбоджа",
        "kp": "КНДР", "kr": "Корея", "kw": "Кувейт", "kz": "Казахстан", "la": "Лаос",
        "lb": "Ливан", "lk": "Шри-Ланка", "lr": "Либерия", "ls": "Лесото", "lt": "Литва",
        "lu": "Люксембург", "lv": "Латвия", "ly": "Ливия", "ma": "Марокко", "mc": "Монако",
        "md": "Молдова", "me": "Черногория", "mg": "Мадагаскар", "mk": "Северная Македония",
        "ml": "Мали", "mm": "Мьянма", "mn": "Монголия", "mo": "Макао", "mt": "Мальта",
        "mu": "Маврикий", "mv": "Мальдивы", "mw": "Малави", "mx": "Мексика", "my": "Малайзия",
        "mz": "Мозамбик", "na": "Намибия", "ne": "Нигер", "ng": "Нигерия", "ni": "Никарагуа",
        "nl": "Нидерланды", "no": "Норвегия", "np": "Непал", "nz": "Новая Зеландия", "om": "Оман",
        "pa": "Панама", "pe": "Перу", "ph": "Филиппины", "pk": "Пакистан", "pl": "Польша",
        "pt": "Португалия", "py": "Парагвай", "qa": "Катар", "re": "Реюньон", "ro": "Румыния",
        "rs": "Сербия", "ru": "Россия", "rw": "Руанда", "sa": "Саудовская Аравия", "sd": "Судан",
        "se": "Швеция", "sg": "Сингапур", "si": "Словения", "sk": "Словакия", "sn": "Сенегал",
        "so": "Сомали", "sr": "Суринам", "sv": "Сальвадор", "sy": "Сирия", "td": "Чад",
        "th": "Таиланд", "tj": "Таджикистан", "tm": "Туркменистан", "tn": "Тунис", "tr": "Турция",
        "tt": "Тринидад и Тобаго", "tw": "Тайвань", "tz": "Танзания", "ua": "Украина",
        "ug": "Уганда", "uk": "Великобритания", "us": "США", "uy": "Уругвай", "uz": "Узбекистан",
        "ve": "Венесуэла", "vn": "Вьетнам", "ye": "Йемен", "za": "ЮАР", "zm": "Замбия",
        "zw": "Зимбабве",
    ]
}
