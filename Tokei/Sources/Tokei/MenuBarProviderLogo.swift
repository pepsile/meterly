import AppKit

enum MenuBarProviderLogo {
    case claude, openAI, gemini, opencode

    var path: CGPath {
        switch self {
        case .claude: return Self.claudePath
        case .openAI: return Self.openAIPath
        case .gemini: return Self.geminiPath
        case .opencode: return Self.opencodePath
        }
    }

    private var color: NSColor {
        switch self {
        case .claude: return NSColor(srgbRed: 217 / 255, green: 119 / 255, blue: 87 / 255, alpha: 1)
        case .openAI:
            // The dark palette lifts the purple to keep the knot visible in a dark menu bar.
            if NSAppearance.currentDrawing().bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
                return NSColor(srgbRed: 155 / 255, green: 138 / 255, blue: 240 / 255, alpha: 1)
            }
            return NSColor(srgbRed: 65 / 255, green: 41 / 255, blue: 145 / 255, alpha: 1)
        case .gemini: return NSColor(srgbRed: 142 / 255, green: 117 / 255, blue: 178 / 255, alpha: 1)
        case .opencode: return NSColor(srgbRed: 86 / 255, green: 180 / 255, blue: 233 / 255, alpha: 1)
        }
    }

    func draw(in rect: CGRect, context: CGContext, monochrome: Bool, opacity: CGFloat) {
        context.saveGState()
        context.translateBy(x: rect.minX, y: rect.maxY)
        context.scaleBy(x: rect.width / 24, y: -rect.height / 24)
        context.setFillColor((monochrome ? NSColor.black : color).withAlphaComponent(opacity).cgColor)
        context.addPath(path)
        context.fillPath()
        context.restoreGState()
    }

    // Vector outlines and palette from Simple Icons (CC0-1.0).
    // https://github.com/simple-icons/simple-icons/blob/develop/LICENSE.md
    // https://github.com/simple-icons/simple-icons/blob/develop/icons/claude.svg
    private static let claudePath: CGPath = {
        let path = CGMutablePath()
        path.move(to: .init(x: 4.7144, y: 15.9555))
        path.addLine(to: .init(x: 9.4318, y: 13.3084))
        path.addLine(to: .init(x: 9.5108, y: 13.0777))
        path.addLine(to: .init(x: 9.4318, y: 12.9502))
        path.addLine(to: .init(x: 9.2011, y: 12.9502))
        path.addLine(to: .init(x: 8.4118, y: 12.9016))
        path.addLine(to: .init(x: 5.7162, y: 12.8287))
        path.addLine(to: .init(x: 3.3787, y: 12.7316))
        path.addLine(to: .init(x: 1.1141, y: 12.6102))
        path.addLine(to: .init(x: 0.5434, y: 12.4887))
        path.addLine(to: .init(x: 0.0091, y: 11.7845))
        path.addLine(to: .init(x: 0.0637, y: 11.4323))
        path.addLine(to: .init(x: 0.5434, y: 11.1105))
        path.addLine(to: .init(x: 1.2294, y: 11.1713))
        path.addLine(to: .init(x: 2.7473, y: 11.2745))
        path.addLine(to: .init(x: 5.0240, y: 11.4323))
        path.addLine(to: .init(x: 6.6754, y: 11.5295))
        path.addLine(to: .init(x: 9.1222, y: 11.7845))
        path.addLine(to: .init(x: 9.5108, y: 11.7845))
        path.addLine(to: .init(x: 9.5654, y: 11.6266))
        path.addLine(to: .init(x: 9.4318, y: 11.5295))
        path.addLine(to: .init(x: 9.3286, y: 11.4323))
        path.addLine(to: .init(x: 6.9730, y: 9.8356))
        path.addLine(to: .init(x: 4.4230, y: 8.1477))
        path.addLine(to: .init(x: 3.0874, y: 7.1763))
        path.addLine(to: .init(x: 2.3649, y: 6.6845))
        path.addLine(to: .init(x: 2.0006, y: 6.2231))
        path.addLine(to: .init(x: 1.8428, y: 5.2153))
        path.addLine(to: .init(x: 2.4985, y: 4.4928))
        path.addLine(to: .init(x: 3.3788, y: 4.5535))
        path.addLine(to: .init(x: 3.6034, y: 4.6142))
        path.addLine(to: .init(x: 4.4959, y: 5.3002))
        path.addLine(to: .init(x: 6.4023, y: 6.7756))
        path.addLine(to: .init(x: 8.8916, y: 8.6092))
        path.addLine(to: .init(x: 9.2559, y: 8.9127))
        path.addLine(to: .init(x: 9.4016, y: 8.8095))
        path.addLine(to: .init(x: 9.4198, y: 8.7367))
        path.addLine(to: .init(x: 9.2558, y: 8.4634))
        path.addLine(to: .init(x: 7.9019, y: 6.0167))
        path.addLine(to: .init(x: 6.4569, y: 3.5274))
        path.addLine(to: .init(x: 5.8134, y: 2.4954))
        path.addLine(to: .init(x: 5.6434, y: 1.8760))
        path.addCurve(to: .init(x: 5.5402, y: 1.1475),
                      control1: .init(x: 5.5827, y: 1.6210), control2: .init(x: 5.5402, y: 1.4086))
        path.addLine(to: .init(x: 6.2870, y: 0.1335))
        path.addLine(to: .init(x: 6.6997, y: 0.0000))
        path.addLine(to: .init(x: 7.6954, y: 0.1336))
        path.addLine(to: .init(x: 8.1144, y: 0.4978))
        path.addLine(to: .init(x: 8.7336, y: 1.9125))
        path.addLine(to: .init(x: 9.7354, y: 4.1407))
        path.addLine(to: .init(x: 11.2897, y: 7.1703))
        path.addLine(to: .init(x: 11.7450, y: 8.0688))
        path.addLine(to: .init(x: 11.9879, y: 8.9006))
        path.addLine(to: .init(x: 12.0789, y: 9.1556))
        path.addLine(to: .init(x: 12.2368, y: 9.1556))
        path.addLine(to: .init(x: 12.2368, y: 9.0099))
        path.addLine(to: .init(x: 12.3643, y: 7.3039))
        path.addLine(to: .init(x: 12.6011, y: 5.2092))
        path.addLine(to: .init(x: 12.8318, y: 2.5135))
        path.addLine(to: .init(x: 12.9107, y: 1.7546))
        path.addLine(to: .init(x: 13.2871, y: 0.8439))
        path.addLine(to: .init(x: 14.0339, y: 0.3521))
        path.addLine(to: .init(x: 14.6167, y: 0.6314))
        path.addLine(to: .init(x: 15.0964, y: 1.3174))
        path.addLine(to: .init(x: 15.0296, y: 1.7607))
        path.addLine(to: .init(x: 14.7443, y: 3.6124))
        path.addLine(to: .init(x: 14.1857, y: 6.5145))
        path.addLine(to: .init(x: 13.8214, y: 8.4574))
        path.addLine(to: .init(x: 14.0339, y: 8.4574))
        path.addLine(to: .init(x: 14.2768, y: 8.2145))
        path.addLine(to: .init(x: 15.2603, y: 6.9092))
        path.addLine(to: .init(x: 16.9117, y: 4.8449))
        path.addLine(to: .init(x: 17.6403, y: 4.0253))
        path.addLine(to: .init(x: 18.4903, y: 3.1207))
        path.addLine(to: .init(x: 19.0367, y: 2.6896))
        path.addLine(to: .init(x: 20.0688, y: 2.6896))
        path.addLine(to: .init(x: 20.8278, y: 3.8189))
        path.addLine(to: .init(x: 20.4878, y: 4.9846))
        path.addLine(to: .init(x: 19.4253, y: 6.3324))
        path.addLine(to: .init(x: 18.5449, y: 7.4738))
        path.addLine(to: .init(x: 17.2821, y: 9.1738))
        path.addLine(to: .init(x: 16.4928, y: 10.5338))
        path.addLine(to: .init(x: 16.5657, y: 10.6431))
        path.addLine(to: .init(x: 16.7539, y: 10.6248))
        path.addLine(to: .init(x: 19.6074, y: 10.0178))
        path.addLine(to: .init(x: 21.1495, y: 9.7384))
        path.addLine(to: .init(x: 22.9891, y: 9.4227))
        path.addLine(to: .init(x: 23.8209, y: 9.8113))
        path.addLine(to: .init(x: 23.9119, y: 10.2059))
        path.addLine(to: .init(x: 23.5841, y: 11.0134))
        path.addLine(to: .init(x: 21.6171, y: 11.4991))
        path.addLine(to: .init(x: 19.3099, y: 11.9605))
        path.addLine(to: .init(x: 15.8735, y: 12.7741))
        path.addLine(to: .init(x: 15.8310, y: 12.8045))
        path.addLine(to: .init(x: 15.8796, y: 12.8652))
        path.addLine(to: .init(x: 17.4278, y: 13.0109))
        path.addLine(to: .init(x: 18.0896, y: 13.0473))
        path.addLine(to: .init(x: 19.7106, y: 13.0473))
        path.addLine(to: .init(x: 22.7281, y: 13.2720))
        path.addLine(to: .init(x: 23.5173, y: 13.7940))
        path.addLine(to: .init(x: 23.9909, y: 14.4316))
        path.addLine(to: .init(x: 23.9119, y: 14.9173))
        path.addLine(to: .init(x: 22.6977, y: 15.5366))
        path.addLine(to: .init(x: 21.0584, y: 15.1480))
        path.addLine(to: .init(x: 17.2334, y: 14.2373))
        path.addLine(to: .init(x: 15.9221, y: 13.9094))
        path.addLine(to: .init(x: 15.7399, y: 13.9094))
        path.addLine(to: .init(x: 15.7399, y: 14.0187))
        path.addLine(to: .init(x: 16.8328, y: 15.0873))
        path.addLine(to: .init(x: 18.8363, y: 16.8965))
        path.addLine(to: .init(x: 21.3438, y: 19.2279))
        path.addLine(to: .init(x: 21.4713, y: 19.8047))
        path.addLine(to: .init(x: 21.1495, y: 20.2601))
        path.addLine(to: .init(x: 20.8095, y: 20.2115))
        path.addLine(to: .init(x: 18.6056, y: 18.5540))
        path.addLine(to: .init(x: 17.7556, y: 17.8072))
        path.addLine(to: .init(x: 15.8310, y: 16.1862))
        path.addLine(to: .init(x: 15.7035, y: 16.1862))
        path.addLine(to: .init(x: 15.7035, y: 16.3562))
        path.addLine(to: .init(x: 16.1467, y: 17.0058))
        path.addLine(to: .init(x: 18.4903, y: 20.5272))
        path.addLine(to: .init(x: 18.6117, y: 21.6079))
        path.addLine(to: .init(x: 18.4417, y: 21.9600))
        path.addLine(to: .init(x: 17.8346, y: 22.1725))
        path.addLine(to: .init(x: 17.1667, y: 22.0511))
        path.addLine(to: .init(x: 15.7946, y: 20.1265))
        path.addLine(to: .init(x: 14.3800, y: 17.9590))
        path.addLine(to: .init(x: 13.2386, y: 16.0162))
        path.addLine(to: .init(x: 13.0989, y: 16.0952))
        path.addLine(to: .init(x: 12.4249, y: 23.3504))
        path.addLine(to: .init(x: 12.1093, y: 23.7207))
        path.addLine(to: .init(x: 11.3807, y: 24.0000))
        path.addLine(to: .init(x: 10.7736, y: 23.5386))
        path.addLine(to: .init(x: 10.4518, y: 22.7918))
        path.addLine(to: .init(x: 10.7736, y: 21.3165))
        path.addLine(to: .init(x: 11.1622, y: 19.3919))
        path.addLine(to: .init(x: 11.4779, y: 17.8619))
        path.addLine(to: .init(x: 11.7632, y: 15.9615))
        path.addLine(to: .init(x: 11.9332, y: 15.3301))
        path.addLine(to: .init(x: 11.9211, y: 15.2876))
        path.addLine(to: .init(x: 11.7814, y: 15.3058))
        path.addLine(to: .init(x: 10.3486, y: 17.2730))
        path.addLine(to: .init(x: 8.1690, y: 20.2176))
        path.addLine(to: .init(x: 6.4447, y: 22.0632))
        path.addLine(to: .init(x: 6.0319, y: 22.2272))
        path.addLine(to: .init(x: 5.3155, y: 21.8568))
        path.addLine(to: .init(x: 5.3822, y: 21.1950))
        path.addLine(to: .init(x: 5.7830, y: 20.6061))
        path.addLine(to: .init(x: 8.1690, y: 17.5704))
        path.addLine(to: .init(x: 9.6079, y: 15.6884))
        path.addLine(to: .init(x: 10.5369, y: 14.6016))
        path.addLine(to: .init(x: 10.5307, y: 14.4437))
        path.addLine(to: .init(x: 10.4761, y: 14.4437))
        path.addLine(to: .init(x: 4.1376, y: 18.5601))
        path.addLine(to: .init(x: 3.0083, y: 18.7058))
        path.addLine(to: .init(x: 2.5226, y: 18.2504))
        path.addLine(to: .init(x: 2.5834, y: 17.5037))
        path.addLine(to: .init(x: 2.8141, y: 17.2608))
        path.addLine(to: .init(x: 4.7205, y: 15.9494))
        path.addLine(to: .init(x: 4.7144, y: 15.9555))
        path.closeSubpath()
        return path
    }()

    // https://github.com/simple-icons/simple-icons/blob/13.0.0/icons/openai.svg
    private static let openAIPath: CGPath = {
        let path = CGMutablePath()
        path.move(to: .init(x: 22.2819, y: 9.8211))
        path.addCurve(to: .init(x: 22.5541, y: 7.3100),
                      control1: .init(x: 22.5502, y: 9.0130), control2: .init(x: 22.6431, y: 8.1569))
        path.addCurve(to: .init(x: 21.7662, y: 4.9103),
                      control1: .init(x: 22.4652, y: 6.4632), control2: .init(x: 22.1966, y: 5.6450))
        path.addCurve(to: .init(x: 18.9840, y: 2.3993),
                      control1: .init(x: 21.1283, y: 3.7999), control2: .init(x: 20.1538, y: 2.9204))
        path.addCurve(to: .init(x: 15.2564, y: 2.0103),
                      control1: .init(x: 17.8142, y: 1.8781), control2: .init(x: 16.5086, y: 1.7419))
        path.addCurve(to: .init(x: 11.5964, y: 0.0599),
                      control1: .init(x: 14.3037, y: 0.9506), control2: .init(x: 13.0073, y: 0.2597))
        path.addCurve(to: .init(x: 7.5387, y: 0.9174),
                      control1: .init(x: 10.1854, y: -0.1399), control2: .init(x: 8.7482, y: 0.1639))
        path.addCurve(to: .init(x: 4.9807, y: 4.1818),
                      control1: .init(x: 6.3292, y: 1.6710), control2: .init(x: 5.4232, y: 2.8272))
        path.addCurve(to: .init(x: 2.6688, y: 5.2002),
                      control1: .init(x: 4.1464, y: 4.3529), control2: .init(x: 3.3581, y: 4.7001))
        path.addCurve(to: .init(x: 0.9830, y: 7.0818),
                      control1: .init(x: 1.9794, y: 5.7003), control2: .init(x: 1.4046, y: 6.3418))
        path.addCurve(to: .init(x: 0.1959, y: 10.7513),
                      control1: .init(x: 0.3381, y: 8.1903), control2: .init(x: 0.0624, y: 9.4758))
        path.addCurve(to: .init(x: 1.7257, y: 14.1784),
                      control1: .init(x: 0.3294, y: 12.0268), control2: .init(x: 0.8653, y: 13.2274))
        path.addCurve(to: .init(x: 1.4507, y: 16.6889),
                      control1: .init(x: 1.4564, y: 14.9861), control2: .init(x: 1.3626, y: 15.8421))
        path.addCurve(to: .init(x: 2.2367, y: 19.0891),
                      control1: .init(x: 1.5389, y: 17.5358), control2: .init(x: 1.8068, y: 18.3541))
        path.addCurve(to: .init(x: 5.0214, y: 21.6007),
                      control1: .init(x: 2.8754, y: 20.1999), control2: .init(x: 3.8508, y: 21.0796))
        path.addCurve(to: .init(x: 8.7513, y: 21.9892),
                      control1: .init(x: 6.1920, y: 22.1219), control2: .init(x: 7.4984, y: 22.2579))
        path.addCurve(to: .init(x: 10.7886, y: 23.4811),
                      control1: .init(x: 9.3165, y: 22.6257), control2: .init(x: 10.0111, y: 23.1344))
        path.addCurve(to: .init(x: 13.2599, y: 24.0000),
                      control1: .init(x: 11.5661, y: 23.8279), control2: .init(x: 12.4086, y: 24.0048))
        path.addCurve(to: .init(x: 16.8318, y: 22.8385),
                      control1: .init(x: 14.5433, y: 24.0012), control2: .init(x: 15.7945, y: 23.5943))
        path.addCurve(to: .init(x: 19.0317, y: 19.7942),
                      control1: .init(x: 17.8690, y: 22.0827), control2: .init(x: 18.6396, y: 21.0163))
        path.addCurve(to: .init(x: 21.3434, y: 18.7754),
                      control1: .init(x: 19.8659, y: 19.6228), control2: .init(x: 20.6540, y: 19.2755))
        path.addCurve(to: .init(x: 23.0294, y: 16.8941),
                      control1: .init(x: 22.0327, y: 18.2753), control2: .init(x: 22.6076, y: 17.6339))
        path.addCurve(to: .init(x: 23.8034, y: 13.2364),
                      control1: .init(x: 23.6666, y: 15.7872), control2: .init(x: 23.9376, y: 14.5065))
        path.addCurve(to: .init(x: 22.2819, y: 9.8212),
                      control1: .init(x: 23.6692, y: 11.9662), control2: .init(x: 23.1364, y: 10.7705))
        path.addLine(to: .init(x: 22.2819, y: 9.8211))
        path.closeSubpath()
        path.move(to: .init(x: 13.2599, y: 22.4292))
        path.addCurve(to: .init(x: 10.3835, y: 21.3884),
                      control1: .init(x: 12.2089, y: 22.4309), control2: .init(x: 11.1901, y: 22.0622))
        path.addLine(to: .init(x: 10.5254, y: 21.3080))
        path.addLine(to: .init(x: 15.3037, y: 18.5498))
        path.addCurve(to: .init(x: 15.5902, y: 18.2611),
                      control1: .init(x: 15.4226, y: 18.4801), control2: .init(x: 15.5214, y: 18.3806))
        path.addCurve(to: .init(x: 15.6964, y: 17.8685),
                      control1: .init(x: 15.6591, y: 18.1417), control2: .init(x: 15.6957, y: 18.0064))
        path.addLine(to: .init(x: 15.6964, y: 11.1316))
        path.addLine(to: .init(x: 17.7164, y: 12.3002))
        path.addCurve(to: .init(x: 17.7416, y: 12.3216),
                      control1: .init(x: 17.7264, y: 12.3053), control2: .init(x: 17.7350, y: 12.3126))
        path.addCurve(to: .init(x: 17.7544, y: 12.3522),
                      control1: .init(x: 17.7482, y: 12.3307), control2: .init(x: 17.7526, y: 12.3412))
        path.addLine(to: .init(x: 17.7544, y: 17.9348))
        path.addCurve(to: .init(x: 16.4352, y: 21.1101),
                      control1: .init(x: 17.7519, y: 19.1256), control2: .init(x: 17.2772, y: 20.2681))
        path.addCurve(to: .init(x: 13.2599, y: 22.4292),
                      control1: .init(x: 15.5932, y: 21.9521), control2: .init(x: 14.4507, y: 22.4267))
        path.addLine(to: .init(x: 13.2599, y: 22.4292))
        path.closeSubpath()
        path.move(to: .init(x: 3.5992, y: 18.3038))
        path.addCurve(to: .init(x: 3.0646, y: 15.2901),
                      control1: .init(x: 3.0721, y: 17.3936), control2: .init(x: 2.8827, y: 16.3260))
        path.addLine(to: .init(x: 3.2066, y: 15.3753))
        path.addLine(to: .init(x: 7.9896, y: 18.1335))
        path.addCurve(to: .init(x: 8.3799, y: 18.2396),
                      control1: .init(x: 8.1079, y: 18.2029), control2: .init(x: 8.2427, y: 18.2396))
        path.addCurve(to: .init(x: 8.7702, y: 18.1335),
                      control1: .init(x: 8.5171, y: 18.2396), control2: .init(x: 8.6519, y: 18.2029))
        path.addLine(to: .init(x: 14.6130, y: 14.7650))
        path.addLine(to: .init(x: 14.6130, y: 17.0974))
        path.addCurve(to: .init(x: 14.6034, y: 17.1319),
                      control1: .init(x: 14.6125, y: 17.1095), control2: .init(x: 14.6092, y: 17.1213))
        path.addCurve(to: .init(x: 14.5798, y: 17.1589),
                      control1: .init(x: 14.5977, y: 17.1426), control2: .init(x: 14.5896, y: 17.1518))
        path.addLine(to: .init(x: 9.7400, y: 19.9502))
        path.addCurve(to: .init(x: 6.3290, y: 20.3973),
                      control1: .init(x: 8.7075, y: 20.5450), control2: .init(x: 7.4799, y: 20.7059))
        path.addCurve(to: .init(x: 3.5992, y: 18.3038),
                      control1: .init(x: 5.1781, y: 20.0888), control2: .init(x: 4.1957, y: 19.3353))
        path.addLine(to: .init(x: 3.5992, y: 18.3038))
        path.closeSubpath()
        path.move(to: .init(x: 2.3408, y: 7.8956))
        path.addCurve(to: .init(x: 4.7063, y: 5.9228),
                      control1: .init(x: 2.8716, y: 6.9796), control2: .init(x: 3.7099, y: 6.2804))
        path.addLine(to: .init(x: 4.7063, y: 11.6000))
        path.addCurve(to: .init(x: 4.8078, y: 11.9913),
                      control1: .init(x: 4.7045, y: 11.7371), control2: .init(x: 4.7396, y: 11.8723))
        path.addCurve(to: .init(x: 5.0942, y: 12.2765),
                      control1: .init(x: 4.8760, y: 12.1103), control2: .init(x: 4.9749, y: 12.2088))
        path.addLine(to: .init(x: 10.9086, y: 15.6308))
        path.addLine(to: .init(x: 8.8885, y: 16.7993))
        path.addCurve(to: .init(x: 8.8530, y: 16.8081),
                      control1: .init(x: 8.8776, y: 16.8051), control2: .init(x: 8.8654, y: 16.8081))
        path.addCurve(to: .init(x: 8.8175, y: 16.7993),
                      control1: .init(x: 8.8406, y: 16.8081), control2: .init(x: 8.8284, y: 16.8051))
        path.addLine(to: .init(x: 3.9872, y: 14.0128))
        path.addCurve(to: .init(x: 1.8956, y: 11.2825),
                      control1: .init(x: 2.9567, y: 13.4154), control2: .init(x: 2.2040, y: 12.4330))
        path.addCurve(to: .init(x: 2.3408, y: 7.8720),
                      control1: .init(x: 1.5871, y: 10.1320), control2: .init(x: 1.7473, y: 8.9048))
        path.addLine(to: .init(x: 2.3408, y: 7.8956))
        path.closeSubpath()
        path.move(to: .init(x: 18.9371, y: 11.7514))
        path.addLine(to: .init(x: 13.1038, y: 8.3640))
        path.addLine(to: .init(x: 15.1192, y: 7.2000))
        path.addCurve(to: .init(x: 15.1547, y: 7.1912),
                      control1: .init(x: 15.1301, y: 7.1942), control2: .init(x: 15.1423, y: 7.1912))
        path.addCurve(to: .init(x: 15.1902, y: 7.2000),
                      control1: .init(x: 15.1671, y: 7.1912), control2: .init(x: 15.1793, y: 7.1942))
        path.addLine(to: .init(x: 20.0205, y: 9.9913))
        path.addCurve(to: .init(x: 22.0763, y: 12.5833),
                      control1: .init(x: 21.0101, y: 10.5623), control2: .init(x: 21.7456, y: 11.4897))
        path.addCurve(to: .init(x: 21.8011, y: 15.8802),
                      control1: .init(x: 22.4070, y: 13.6769), control2: .init(x: 22.3085, y: 14.8565))
        path.addCurve(to: .init(x: 19.3440, y: 18.0955),
                      control1: .init(x: 21.2937, y: 16.9038), control2: .init(x: 20.4146, y: 17.6965))
        path.addLine(to: .init(x: 19.3440, y: 12.4183))
        path.addCurve(to: .init(x: 19.2287, y: 12.0310),
                      control1: .init(x: 19.3398, y: 12.2814), control2: .init(x: 19.3001, y: 12.1479))
        path.addCurve(to: .init(x: 18.9370, y: 11.7513),
                      control1: .init(x: 19.1574, y: 11.9140), control2: .init(x: 19.0568, y: 11.8176))
        path.addLine(to: .init(x: 18.9371, y: 11.7514))
        path.closeSubpath()
        path.move(to: .init(x: 20.9478, y: 8.7283))
        path.addLine(to: .init(x: 20.8058, y: 8.6431))
        path.addLine(to: .init(x: 16.0323, y: 5.8613))
        path.addCurve(to: .init(x: 15.6396, y: 5.7546),
                      control1: .init(x: 15.9132, y: 5.7914), control2: .init(x: 15.7777, y: 5.7546))
        path.addCurve(to: .init(x: 15.2469, y: 5.8613),
                      control1: .init(x: 15.5015, y: 5.7546), control2: .init(x: 15.3660, y: 5.7914))
        path.addLine(to: .init(x: 9.4090, y: 9.2297))
        path.addLine(to: .init(x: 9.4090, y: 6.8974))
        path.addCurve(to: .init(x: 9.4147, y: 6.8627),
                      control1: .init(x: 9.4078, y: 6.8855), control2: .init(x: 9.4097, y: 6.8736))
        path.addCurve(to: .init(x: 9.4374, y: 6.8359),
                      control1: .init(x: 9.4197, y: 6.8519), control2: .init(x: 9.4276, y: 6.8426))
        path.addLine(to: .init(x: 14.2677, y: 4.0493))
        path.addCurve(to: .init(x: 17.5474, y: 3.5690),
                      control1: .init(x: 15.2597, y: 3.4778), control2: .init(x: 16.4333, y: 3.3060))
        path.addCurve(to: .init(x: 20.2660, y: 5.4655),
                      control1: .init(x: 18.6616, y: 3.8321), control2: .init(x: 19.6344, y: 4.5107))
        path.addCurve(to: .init(x: 20.9479, y: 8.7093),
                      control1: .init(x: 20.8976, y: 6.4203), control2: .init(x: 21.1416, y: 7.5810))
        path.addLine(to: .init(x: 20.9478, y: 8.7283))
        path.closeSubpath()
        path.move(to: .init(x: 8.3065, y: 12.8630))
        path.addLine(to: .init(x: 6.2865, y: 11.6992))
        path.addCurve(to: .init(x: 6.2612, y: 11.6751),
                      control1: .init(x: 6.2764, y: 11.6931), control2: .init(x: 6.2678, y: 11.6849))
        path.addCurve(to: .init(x: 6.2485, y: 11.6425),
                      control1: .init(x: 6.2546, y: 11.6653), control2: .init(x: 6.2503, y: 11.6542))
        path.addLine(to: .init(x: 6.2485, y: 6.0742))
        path.addCurve(to: .init(x: 7.4731, y: 2.9946),
                      control1: .init(x: 6.2500, y: 4.9296), control2: .init(x: 6.6882, y: 3.8276))
        path.addCurve(to: .init(x: 10.4746, y: 1.5892),
                      control1: .init(x: 8.2581, y: 2.1615), control2: .init(x: 9.3321, y: 1.6586))
        path.addCurve(to: .init(x: 13.6242, y: 2.6205),
                      control1: .init(x: 11.6171, y: 1.5197), control2: .init(x: 12.7441, y: 1.8887))
        path.addLine(to: .init(x: 13.4822, y: 2.7010))
        path.addLine(to: .init(x: 8.7040, y: 5.4590))
        path.addCurve(to: .init(x: 8.4175, y: 5.7477),
                      control1: .init(x: 8.5851, y: 5.5287), control2: .init(x: 8.4863, y: 5.6282))
        path.addCurve(to: .init(x: 8.3113, y: 6.1403),
                      control1: .init(x: 8.3486, y: 5.8671), control2: .init(x: 8.3120, y: 6.0024))
        path.addLine(to: .init(x: 8.3065, y: 12.8630))
        path.closeSubpath()
        path.move(to: .init(x: 9.4041, y: 10.4976))
        path.addLine(to: .init(x: 12.0061, y: 8.9978))
        path.addLine(to: .init(x: 14.6130, y: 10.4976))
        path.addLine(to: .init(x: 14.6130, y: 13.4970))
        path.addLine(to: .init(x: 12.0156, y: 14.9967))
        path.addLine(to: .init(x: 9.4089, y: 13.4970))
        path.addLine(to: .init(x: 9.4041, y: 10.4976))
        path.closeSubpath()
        return path
    }()

    // https://github.com/simple-icons/simple-icons/blob/develop/icons/googlegemini.svg
    private static let geminiPath: CGPath = {
        let path = CGMutablePath()
        path.move(to: .init(x: 11.0400, y: 19.3200))
        path.addQuadCurve(to: .init(x: 12.0000, y: 24.0000), control: .init(x: 12.0000, y: 21.5100))
        path.addQuadCurve(to: .init(x: 12.9300, y: 19.3200), control: .init(x: 12.0000, y: 21.5100))
        path.addQuadCurve(to: .init(x: 15.5100, y: 15.5100), control: .init(x: 13.8900, y: 17.1300))
        path.addQuadCurve(to: .init(x: 19.3200, y: 12.9600), control: .init(x: 17.1300, y: 13.8900))
        path.addQuadCurve(to: .init(x: 24.0000, y: 12.0000), control: .init(x: 21.5100, y: 12.0000))
        path.addQuadCurve(to: .init(x: 19.3200, y: 11.0700), control: .init(x: 21.5100, y: 12.0000))
        path.addCurve(to: .init(x: 15.5100, y: 8.4900),
                      control1: .init(x: 17.8990, y: 10.4573), control2: .init(x: 16.6064, y: 9.5820))
        path.addCurve(to: .init(x: 12.9300, y: 4.6800),
                      control1: .init(x: 14.4180, y: 7.3936), control2: .init(x: 13.5427, y: 6.1010))
        path.addQuadCurve(to: .init(x: 12.0000, y: 0.0000), control: .init(x: 12.0000, y: 2.4900))
        path.addQuadCurve(to: .init(x: 11.0400, y: 4.6800), control: .init(x: 12.0000, y: 2.4900))
        path.addQuadCurve(to: .init(x: 8.4900, y: 8.4900), control: .init(x: 10.1100, y: 6.8700))
        path.addCurve(to: .init(x: 4.6800, y: 11.0700),
                      control1: .init(x: 7.3936, y: 9.5820), control2: .init(x: 6.1010, y: 10.4573))
        path.addQuadCurve(to: .init(x: 0.0000, y: 12.0000), control: .init(x: 2.4900, y: 12.0000))
        path.addQuadCurve(to: .init(x: 4.6800, y: 12.9600), control: .init(x: 2.4900, y: 12.0000))
        path.addQuadCurve(to: .init(x: 8.4900, y: 15.5100), control: .init(x: 6.8700, y: 13.8900))
        path.addQuadCurve(to: .init(x: 11.0400, y: 19.3200), control: .init(x: 10.1100, y: 17.1300))
        path.closeSubpath()
        return path
    }()

    // OpenCode geometric nested-square mark (24×24 viewBox, opposing windings for non-zero fill).
    private static let opencodePath: CGPath = {
        let path = CGMutablePath()
        // Outer square (CW)
        path.move(to: .init(x: 3, y: 2))
        path.addLine(to: .init(x: 21, y: 2))
        path.addLine(to: .init(x: 21, y: 22))
        path.addLine(to: .init(x: 3, y: 22))
        path.closeSubpath()
        // Inner cutout (CCW)
        path.move(to: .init(x: 7, y: 6))
        path.addLine(to: .init(x: 7, y: 18))
        path.addLine(to: .init(x: 17, y: 18))
        path.addLine(to: .init(x: 17, y: 6))
        path.closeSubpath()
        // Center square (CW)
        path.move(to: .init(x: 10, y: 11))
        path.addLine(to: .init(x: 14, y: 11))
        path.addLine(to: .init(x: 14, y: 15))
        path.addLine(to: .init(x: 10, y: 15))
        path.closeSubpath()
        return path
    }()
}
