import AppKit
import SwiftUI
import UniformTypeIdentifiers
import ImageIO

private func png(_ img:CGImage) -> Data? {
    let data=NSMutableData()
    guard let dst=CGImageDestinationCreateWithData(data,UTType.png.identifier as CFString,1,nil) else { return nil }
    CGImageDestinationAddImage(dst,img,nil)
    return CGImageDestinationFinalize(dst) ? data as Data : nil
}

private let kinds:[UTType]=[.png,.jpeg,.heic,.tiff]

@MainActor private final class Studio:ObservableObject {
    @Published var frame:XeFrame?
    @Published var split=0.46
    @Published var preset=1
    @Published var english=false
    @Published var name=""
    var effects:[String] {
        english ? ["Original","Mono","Detail","Warm"] : ["原图","黑白","细节增强","暖色"]
    }
    func t(_ zh:String,_ en:String) -> String { english ? en : zh }
    private func loadError(_ message:String) -> String {
        guard english else { return message }
        if message.hasPrefix("请选择完整") {
            return "Choose a complete, single still image up to 8,192 pixels per side and 16,777,216 pixels in total."
        }
        if message.hasPrefix("显卡编译器") {
            return "The graphics compiler could not process this request. If a Metal capture is active, stop it and try again."
        }
        if message.hasPrefix("无法创建") { return "Could not create the Metal pipeline. Check the device and shader library." }
        if message.hasPrefix("三维场景") { return "The scene could not be rendered. Check the Metal graphics pipeline." }
        return "Metal could not process this image. Your current image is unchanged."
    }
    @Published var busy=false
    @Published var issue:String?
    @Published private(set) var savedURL:URL?
    private var input:URL?
    func load(_ url:URL?=nil,effect:Int?=nil) {
        guard !busy else { return }
        let old=effect == nil ? nil : frame
        let choice=effect ?? preset
        let source=effect == nil ? url : input
        busy=true
        DispatchQueue.global(qos:.userInitiated).async {
            let next=XeLoad(source,old,UInt32(choice))
            DispatchQueue.main.async {
                self.busy=false
                guard next.message.isEmpty else { self.issue=self.loadError(next.message); return }
                self.frame=next
                self.input=source
                self.preset=choice
                self.name=source?.lastPathComponent ?? ""
                self.savedURL=nil
                if effect == nil { self.split=0.46 }
            }
        }
    }
    func open() {
        guard !busy else { return }
        let p=NSOpenPanel()
        p.allowedContentTypes=kinds
        p.allowsMultipleSelection=false
        busy=true
        p.begin { reply in
            self.busy=false
            if reply == .OK, let url=p.url { self.load(url) }
        }
    }
    func export(compare:Bool) {
        guard let f=frame,!busy else { return }
        let p=NSSavePanel()
        p.allowedContentTypes=[.png]
        p.nameFieldStringValue=(input?.deletingPathExtension().lastPathComponent ?? "Xe Studio")+"-"+(compare ? t("对比","Comparison") : effects[preset])+".png"
        let ratio=Float(split)
        let original=input?.resolvingSymlinksInPath().standardizedFileURL
        busy=true
        p.begin { reply in
            guard reply == .OK, let url=p.url else { self.busy=false;return }
            let key:URLResourceKey = .fileResourceIdentifierKey
            let dest=try? url.resourceValues(forKeys:[key]).fileResourceIdentifier
            let src=try? original?.resourceValues(forKeys:[key]).fileResourceIdentifier
            guard url.resolvingSymlinksInPath().standardizedFileURL != original,
                  src?.isEqual(dest) != true else {
                self.busy=false; self.issue=self.t("请另选文件名，保留打开的原图。","Choose a different name to keep the original file.");return
            }
            DispatchQueue.global(qos:.userInitiated).async {
                // Drain ImageIO and Metal temporaries before marking the export complete.
                let ok=autoreleasepool {
                    let image=compare ? XeCompare(f,ratio) : f.after
                    return image.flatMap(png).map { data in
                        do { try data.write(to:url,options:.atomic);return true } catch { return false }
                    } ?? false
                }
                DispatchQueue.main.async {
                    self.busy=false
                    if ok {self.savedURL=url}
                    else {self.issue=self.t("导出失败，请检查可用空间和写入权限。","Export failed. Check free space and write permissions.")}
                }
            }
        }
    }
    func reveal() { if let savedURL { NSWorkspace.shared.activateFileViewerSelecting([savedURL]) } }
}

private struct Comparison:View {
    @ObservedObject var model:Studio
    let a,b:CGImage
    @State private var drag:Double?
    var body:some View {
        GeometryReader { geo in
            let w=geo.size.width, h=geo.size.height
            let x=w*model.split
            ZStack(alignment:.leading) {
                Image(decorative:b,scale:1).resizable().frame(width:w,height:h)
                    .mask(alignment:.trailing) { Rectangle().frame(width:max(0,w-x)) }
                Image(decorative:a,scale:1).resizable().frame(width:w,height:h)
                    .mask(alignment:.leading) { Rectangle().frame(width:x) }
                if model.preset != 0 {
                    HStack {
                        if x>90 { tag(model.effects[0]) }
                        Spacer()
                        if w-x>100 {tag(model.effects[model.preset])}
                    }.padding(16).frame(maxHeight:.infinity,alignment:.top)
                    if x>0 && x<w {
                        Rectangle().fill(.white).frame(width:1.5).shadow(radius:2).position(x:x,y:h/2)
                    }
                    Image(systemName:"arrow.left.and.right").font(.body.bold()).foregroundStyle(.black)
                        .frame(width:32,height:32).background(.white,in:Circle()).shadow(radius:4)
                        .position(x:max(17,min(x,w-17)),y:h/2)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius:10))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance:0).onChanged { e in
                guard model.preset != 0 else{return}
                let grab=abs(e.startLocation.x-x)<20 ? x-e.startLocation.x : 0
                if drag == nil { drag=grab }
                model.split=max(0,min(1,(e.location.x+(drag ?? 0))/max(w,1)))
            }.onEnded { _ in drag=nil })
            .accessibilityElement(children:.ignore).accessibilityLabel(model.t("图片对比，左侧原图，右侧效果","Image comparison, original on the left, effect on the right"))
        }.aspectRatio(Double(a.width)/Double(a.height),contentMode:.fit)
    }
    private func tag(_ title:String)->some View {
        Text(title).font(.callout.weight(.medium)).foregroundStyle(.white)
            .padding(.horizontal,11).padding(.vertical,5).background(.black.opacity(0.56),in:Capsule())
    }
}

private struct Workspace:View {
    @ObservedObject var model:Studio
    @State private var targeting=false
    var body:some View {
        let t=model.t
        let splitDisabled=model.preset==0 || model.frame == nil || model.busy
        VStack(spacing:0) {
            HStack(spacing:12) {
                Button { model.open() } label:{ Label(t("打开图片","Open Image"),systemImage:"folder") }
                    .keyboardShortcut("o").disabled(model.busy)
                Button { model.load() } label:{ Label(t("内置场景","Built-in Scene"),systemImage:"cube") }.disabled(model.busy)
                Spacer()
                Text(model.frame == nil ? "" : model.name.isEmpty ? t("内置场景","Built-in scene") : model.name).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                Spacer()
                Menu(t("导出 PNG","Export PNG")) {
                    Button(t("导出效果图","Export Edited Image")) {model.export(compare:false)}.keyboardShortcut("s")
                    Button(t("导出左右对比图","Export Split Comparison")) {model.export(compare:true)}.keyboardShortcut("s",modifiers:[.command,.shift])
                } primaryAction:{ model.export(compare:false) }
                .fixedSize().buttonStyle(.borderedProminent).disabled(model.busy || model.frame == nil)
            }.padding(.horizontal,20).padding(.vertical,14)
            Divider()
            ZStack {
                Color(white:0.075)
                if let f=model.frame,let a=f.before,let b=f.after {
                    Comparison(model:model,a:a,b:b).padding(18)
                } else if !model.busy {
                    VStack(spacing:12) {
                        Image(systemName:"photo.on.rectangle.angled").font(.system(size:36))
                        Text(t("打开或拖入一张图片","Open or drop a photo here")).font(.title2)
                        Text(t("PNG、JPEG、HEIC、TIFF · 也可点「内置场景」体验效果",
                               "PNG, JPEG, HEIC or TIFF · Try the built-in scene to explore effects."))
                            .foregroundStyle(.white.opacity(0.72))
                    }.foregroundStyle(.white)
                }
                if model.busy {ProgressView().controlSize(.small).padding(16).background(.regularMaterial,in:Circle())}
                if targeting {RoundedRectangle(cornerRadius:10).stroke(.blue,lineWidth:3).padding(6)}
            }
            .dropDestination(for:URL.self) { urls,_ in
                guard !model.busy, urls.count==1,let url=urls.first,url.isFileURL else {return false}
                model.load(url);return true
            } isTargeted:{ targeting=$0 }
            Divider()
            HStack(spacing:18) {
                Picker(t("效果","Effect"),selection:Binding(get:{model.preset},set:{ model.load(effect:$0) })) {
                    ForEach(0..<4,id:\.self) { i in Text(model.effects[i]).tag(i) }
                }.pickerStyle(.segmented).labelsHidden().frame(maxWidth:360).disabled(model.busy || model.frame==nil)
                Spacer()
                Text(t("原图占比","Original"))
                Slider(value:$model.split,in:0...1).labelsHidden().frame(maxWidth:190).disabled(splitDisabled)
                    .accessibilityLabel(t("原图占比","Original"))
                Text(model.split,format:.percent.precision(.fractionLength(0))).monospacedDigit().frame(width:44)
                Button {model.split=0.5} label:{Image(systemName:"rectangle.split.2x1")}.help(t("恢复左右各半","Reset split to 50%")).disabled(splitDisabled)
            }.padding(.horizontal,20).padding(.top,14)
            HStack {
                if let f=model.frame,let a=f.before {
                    Text("\(a.width) × \(a.height)  ·  sRGB  ·  Metal")
                }
                Spacer()
                if model.savedURL != nil {Button(t("在访达中显示","Show in Finder")){model.reveal()}.buttonStyle(.link)}
                else { Text(t("拖动分界线对比 · 导出默认保存完整效果图","Drag to compare · Export saves the full edited image by default")) }
            }.font(.caption).foregroundStyle(.secondary).padding(.horizontal,21).padding(.vertical,11)
        }
        .frame(minWidth:760,minHeight:550)
        .alert(t("无法完成操作","Unable to complete the operation"),isPresented:Binding(get:{model.issue != nil},set:{if !$0 {model.issue=nil}})) {
            Button(t("好","OK"),role:.cancel){}
        } message:{Text(model.issue ?? "")}
    }
}

#if XE_CONTROL
private struct StudioContent:View {
    @AppStorage("interfaceLanguage") private var lang=Lang.systemDefault
    @ObservedObject var model:Studio
    var body:some View {
        Workspace(model:model)
            .onChange(of:lang,initial:true) { _,value in model.english = value == .en }
    }
}

// An explicit tool window avoids restoring an image or running a scene on launch.
// Closing it releases the source, processed pixels, and selected file URLs together.
@MainActor final class XeStudioWindow:NSObject,NSWindowDelegate {
    static let shared=XeStudioWindow()
    private var window:NSWindow?
    private var model:Studio?

    func show() {
        if let window {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
            return
        }
        let model=Studio()
        let host=NSHostingController(rootView:StudioContent(model:model))
        let window=NSWindow(contentViewController:host)
        window.title="Xe Studio"
        window.styleMask=[.titled,.closable,.miniaturizable,.resizable]
        window.isRestorable=false
        window.isReleasedWhenClosed=false
        window.contentMinSize=NSSize(width:760,height:550)
        window.setContentSize(NSSize(width:1040,height:740))
        window.center()
        window.delegate=self
        self.model=model
        self.window=window
        window.makeKeyAndOrderFront(nil)
    }
    func windowShouldClose(_ sender:NSWindow) -> Bool { model?.busy != true }
    func windowWillClose(_ notification:Notification) {
        window=nil
        model=nil
    }
}
#else
@main private struct XeStudio:App {
    @StateObject private var model=Studio()
    init() { StudioCommand.runIfRequested() }
    var body:some Scene {
        Window("Xe Studio",id:"studio") {
            Workspace(model:model).onAppear { if model.frame==nil {model.load()} }
        }.defaultSize(width:1040,height:740)
    }
}
#endif

@MainActor enum StudioCommand {
    static func runIfRequested() {
        var args=CommandLine.arguments
        guard args.count>1 else { return }
        #if XE_CONTROL
        let prefix="--studio-"
        guard args[1].hasPrefix(prefix) else { return }
        args[1]="--"+String(args[1].dropFirst(prefix.count))
        #else
        guard args[1].hasPrefix("--") else { return }
        #endif
        if ["--ops","--render","--probe","--memory"].contains(args[1]) {
            guard args.count==2 else { exit(2) }
            exit(XeChecks(args[1]))
        }
        do { try process(args);exit(0) }
        catch { FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8));exit(1) }
    }
    private static func process(_ args:[String]) throws {
        guard args.count==5,["--process","--preview"].contains(args[1]),
              let i=UInt32(args[4]),i<4 else {exit(2)}
        let output=URL(fileURLWithPath:args[3],isDirectory:true)
        let url=args[2]=="--scene" ? nil : URL(fileURLWithPath:args[2])
        let f=XeLoad(url,nil,i)
        guard f.message.isEmpty,let a=f.before,let b=f.after,let c=XeCompare(f,0.46) else {
            FileHandle.standardError.write(Data((f.message+"\n").utf8));exit(7)
        }
        let cut=Int(Double(Float(0.46))*Double(a.width))
        guard let u=a.dataProvider?.data,let v=b.dataProvider?.data,let w=c.dataProvider?.data,
              a.width==b.width,b.width==c.width,a.height==b.height,b.height==c.height else {exit(8)}
        try withExtendedLifetime((u,v,w)) {
            guard let l=CFDataGetBytePtr(u),let r=CFDataGetBytePtr(v),let s=CFDataGetBytePtr(w) else {exit(8)}
            for y in 0..<a.height {
                let row=s+y*c.bytesPerRow
                guard memcmp(row,l+y*a.bytesPerRow,cut*4)==0,
                      memcmp(row+cut*4,r+y*b.bytesPerRow+cut*4,(a.width-cut)*4)==0 else {exit(8)}
            }
            try FileManager.default.createDirectory(at:output,withIntermediateDirectories:false)
        }
        func write(_ img:CGImage,_ name:String)throws {
            guard let bytes=png(img) else {exit(9)}
            try bytes.write(to:output.appendingPathComponent(name+".png"),options:.withoutOverwriting)
        }
        try write(a,"source");try write(b,"result");try write(c,"compare")
        if args[1]=="--preview" {
            _=NSApplication.shared
            let m=Studio()
            m.frame=f;m.preset=Int(i);m.name=url?.lastPathComponent ?? ""
            #if XE_CONTROL
            let language=UserDefaults.standard.string(forKey:"interfaceLanguage").flatMap(Lang.init(rawValue:)) ?? Lang.systemDefault
            m.english=language == .en
            #endif
            let view=NSHostingView(rootView:Workspace(model:m).frame(width:1040,height:740).background(Color(nsColor:.windowBackgroundColor)))
            view.frame=NSRect(x:0,y:0,width:1040,height:740)
            view.layoutSubtreeIfNeeded()
            guard let rep=view.bitmapImageRepForCachingDisplay(in:view.bounds) else {exit(9)}
            view.cacheDisplay(in:view.bounds,to:rep)
            guard let img=rep.cgImage else {exit(9)}
            try write(img,"studio")
        }
        print("preset=\(i) width=\(a.width) height=\(a.height) boundary=\(cut) matched=\(a.width*a.height) ms=\(f.elapsedMS)")
    }
}
