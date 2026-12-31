#pragma once
#include <string>
#include <limits.h>
#include <cstdlib>
#include <sys/stat.h>

namespace xeBoundary {
// The executable path of a running app may name a hard-linked code-signing
// clone. Never accept an alias on a bundle name or a suffix alone.
struct Layout {
    std::string contents, binary, stem;
    bool clone=false;
    explicit operator bool() const { return !contents.empty(); }
};

inline Layout mainImage(const std::string& path) {
    for (const bool clone:{false,true}) {
        const std::string suffix=clone ? ".app.bundle/Contents/" : ".app/Contents/";
        const std::string marker=suffix+"MacOS/";
        const auto pos=path.rfind(marker);
        if (pos==std::string::npos || pos+marker.size()>=path.size() ||
            path.find('/',pos+marker.size())!=std::string::npos) continue;
        const auto slash=path.rfind('/',pos);
        if (slash==std::string::npos || slash+1>=pos) continue;
        return {path.substr(0,pos+suffix.size()),path.substr(pos+suffix.size()),
                path.substr(slash+1,pos-slash-1),clone};
    }
    return {};
}
// xcodebuild is a command-line entry inside Xcode, not a GUI executable.
// Keep it separate from mainImage: a launched tool is never reclassified
// as an application. Only a selected root can own its verified descendants.
inline bool buildCommand(const std::string& path) {
    const std::string suffix="/Developer/usr/bin/xcodebuild";
    return path=="/usr/bin/xcodebuild" ||
           (path.size()>suffix.size() && path[0]=='/' &&
            path.compare(path.size()-suffix.size(),suffix.size(),suffix)==0);
}
inline Layout buildImage(const std::string& path) {
    const std::string binary="Developer/usr/bin/xcodebuild";
    if (path.size()<=binary.size() || !buildCommand(path)) return {};
    auto layout=mainImage(path.substr(0,path.size()-binary.size())+"MacOS/Xcode");
    if (!layout || layout.contents+binary!=path) return {};
    const std::string front=layout.contents+"MacOS/Xcode";
    struct stat st{};
    for (const auto *file:{front.c_str(),path.c_str()})
        if (lstat(file,&st) || !S_ISREG(st.st_mode) || !(st.st_mode&0111)) return {};
    layout.binary=binary;
    return layout;
}
inline Layout selectedRoot(const std::string& path) {
    auto result=mainImage(path);
    return result ? result : buildImage(path);
}
inline bool sameFile(const std::string& a,const std::string& b) {
    struct stat x{},y{};
    char left[PATH_MAX]{},right[PATH_MAX]{};
    return realpath(a.c_str(),left) && a==left && realpath(b.c_str(),right) && b==right &&
           !stat(left,&x) && !stat(right,&y) && S_ISREG(x.st_mode) && S_ISREG(y.st_mode) &&
           x.st_dev==y.st_dev && x.st_ino==y.st_ino;
}
// A kernel path lookup may switch between names of the same signed
// executable between the two reads of a scan. Keep all identity checks.
inline bool sameImagePath(const std::string& a,const std::string& b) {
    if (a==b) return true;
    const std::string suffix=".app.bundle/Contents/";
    const auto left=a.find(suffix),right=b.find(suffix);
    if (left==std::string::npos && right==std::string::npos) return false;
    const auto& alias=left==std::string::npos ? b : a;
    const auto& normal=left==std::string::npos ? a : b;
    const auto split=alias.find(suffix),slash=alias.rfind('/',split);
    if (slash==std::string::npos || slash+1>=split) return false;
    const bool both=left!=std::string::npos && right!=std::string::npos;
    const std::string expected=alias.substr(slash,split-slash)+(both ? suffix : ".app/Contents/")+
                               alias.substr(split+suffix.size());
    return normal.size()>=expected.size() &&
           normal.compare(normal.size()-expected.size(),expected.size(),expected)==0 && sameFile(alias,normal);
}

// A possible second bundle location still needs file identity. When
// validation fails, do not reclassify an ambiguous helper as an external app.
inline bool alternative(const Layout& root,const std::string& child) {
    if (!root || !child.compare(0,root.contents.size(),root.contents)) return false;
    return child.find("/"+root.stem+".app.bundle/Contents/")!=std::string::npos ||
           (root.clone && child.find("/"+root.stem+".app/Contents/")!=std::string::npos);
}

inline bool within(const Layout& root,const std::string& child) {
    if (!root) return false;
    if (!child.compare(0,root.contents.size(),root.contents)) return true;
    // An app and its helpers may appear under distinct clone roots.
    // xeMember resolves Frameworks/Versions/Current before entering here.
    for (const bool clone:{false,true}) {
        if (!clone && !root.clone) continue;
        const std::string other="/"+root.stem+(clone ? ".app.bundle/Contents/" : ".app/Contents/");
        const auto boundary=child.find(other);
        if (boundary==std::string::npos) continue;
        const auto contents=child.substr(0,boundary+other.size());
        return sameFile(root.contents+root.binary,contents+root.binary) &&
               sameFile(root.contents+child.substr(contents.size()),child);
    }
    return false;
}
}
