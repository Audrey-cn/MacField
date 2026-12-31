enum XeRelease {
    static let version = "2.52.1"
    static let build = 139

    static func supportFolder(for identifier: String?) -> String {
        switch identifier {
        case "local.xecontrol.dashboard": "XeControl"
        case "io.github.audrey-cn.XeControl.beta": "XeControlBeta"
        default: "XeControlDev"
        }
    }
}
