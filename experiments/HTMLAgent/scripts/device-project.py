"""Generate a standalone native iPad build under LAB_OUTPUT. There is no installation step."""
import json, os, plistlib, subprocess
from pathlib import Path

base = Path(__file__).resolve().parents[1]
out = Path(os.environ.get("LAB_OUTPUT", base/"build")).resolve()/"device"
target = "InkHTMLLab"
version = json.loads((base/"package.json").read_text())["version"]
project = out/(target+".xcodeproj")
project.mkdir(exist_ok=True, parents=True)
icons = out/"Assets.xcassets"/"AppIcon.appiconset"
icons.mkdir(exist_ok=True, parents=True)
info = {"version":1, "author":"xcode"}
(icons.parent/"Contents.json").write_text(json.dumps({"info":info}))
(icons/"Contents.json").write_text(json.dumps({"info":info,"images":[
    {"filename":"AppIcon.png","size":"1024x1024","platform":"ios","idiom":"universal"}]}))
subprocess.run(["swift", "scripts/Icon.swift",str(icons),"--ipad"],cwd=base,check=True)
subprocess.run(["node","scripts/bundle.mjs"],cwd=base,env=dict(os.environ,LAB_RESOURCES=str(out)),check=True)
bundle = {
    "CFBundleDevelopmentRegion":"zh_CN","CFBundleDisplayName":"墨页课件工坊","CFBundleName":"墨页课件工坊",
    "CFBundleExecutable":"$(EXECUTABLE_NAME)","CFBundleIdentifier":"$(PRODUCT_BUNDLE_IDENTIFIER)",
    "CFBundleInfoDictionaryVersion":"6.0","CFBundleShortVersionString":version,"CFBundleVersion":"3",
    "CFBundlePackageType":"APPL","CFBundleLocalizations":["zh_CN"],"LSRequiresIPhoneOS":True,
    "NSAppTransportSecurity":{"NSAllowsLocalNetworking":True},
    "NSLocalNetworkUsageDescription":"按您设置的局域网地址查询模型并发送编程请求。",
    "UIApplicationSceneManifest":{"UIApplicationSupportsMultipleScenes":False,"UISceneConfigurations":{}},
    "UILaunchScreen":{},"UIRequiresFullScreen":False,
    "UISupportedInterfaceOrientations":["UIInterfaceOrientation"+s for s in
        ["LandscapeLeft","LandscapeRight","Portrait","PortraitUpsideDown"]],
}
(out/"Info.plist").write_bytes(plistlib.dumps(bundle))

objects = {}
def obj(isa, **fields):
    oid = f"{len(objects)+1:024X}"
    objects[oid] = dict(isa=isa, **fields)
    return oid
def configs(values):
    ids=[]
    for label in ("Debug","Release"):
        cfg = dict(values)
        if "SWIFT_VERSION" in values:
            cfg["SWIFT_OPTIMIZATION_LEVEL"]="-O" if label=="Release" else "-Onone"
            if label=="Debug":
                cfg["SWIFT_ACTIVE_COMPILATION_CONDITIONS"]="DEBUG LAB_DEVICE_CHECK"
        ids.append(obj("XCBuildConfiguration",name=label,buildSettings=cfg))
    return obj("XCConfigurationList",buildConfigurations=ids,defaultConfigurationIsVisible="0",defaultConfigurationName="Debug")
refs=[]
def buildfile(path,kind):
    ref=obj("PBXFileReference",lastKnownFileType=kind,path=str(path),sourceTree="<absolute>")
    refs.append(ref)
    return obj("PBXBuildFile",fileRef=ref)
files=sorted((base/"native").glob("*.swift"))
files.append(base/"tests"/"DeviceSmoke.swift")
src=[buildfile(f,"sourcecode.swift") for f in files]
assets=[buildfile(out/f,t) for f,t in [
    ("editor.html","text.html"),("THIRD_PARTY.txt","text"),("Assets.xcassets","folder.assetcatalog")]]
def phase(name,entries):
    return obj("PBX"+name+"BuildPhase",buildActionMask="2147483647",files=entries,runOnlyForDeploymentPostprocessing="0")
app=obj("PBXFileReference",explicitFileType="wrapper.application",includeInIndex="0",path=target+".app",sourceTree="BUILT_PRODUCTS_DIR")
products=obj("PBXGroup",name="Products",children=[app],sourceTree="<group>")
root=obj("PBXGroup",sourceTree="<group>",children=refs+[products])
settings=dict(PRODUCT_BUNDLE_IDENTIFIER="cn.inkbridge.html-lab", PRODUCT_NAME=target,
    INFOPLIST_FILE="Info.plist", CODE_SIGN_STYLE="Automatic", SDKROOT="iphoneos",TARGETED_DEVICE_FAMILY="2",
    ASSETCATALOG_COMPILER_APPICON_NAME="AppIcon", GENERATE_INFOPLIST_FILE="NO", SWIFT_VERSION="5.0",
    LD_RUNPATH_SEARCH_PATHS="$(inherited) @executable_path/Frameworks",SWIFT_EMIT_LOC_STRINGS="NO",
    SUPPORTS_MACCATALYST="NO",SUPPORTS_MAC_DESIGNED_FOR_IPHONE_IPAD="NO",
    IPHONEOS_DEPLOYMENT_TARGET="17.0",SUPPORTED_PLATFORMS="iphoneos iphonesimulator",
    CLANG_ENABLE_MODULES="YES",ENABLE_TESTABILITY="NO")
ref=obj("PBXNativeTarget",buildConfigurationList=configs(settings),productName=target,name=target,
    buildRules=[],dependencies=[],productReference=app,productType="com.apple.product-type.application",
    buildPhases=[phase("Sources",src),phase("Frameworks",[]),phase("Resources",assets)])
proj=obj("PBXProject",attributes={"LastSwiftUpdateCheck":"1600","TargetAttributes":{ref:{"ProvisioningStyle":"Automatic"}}},
    buildConfigurationList=configs({"ALWAYS_SEARCH_USER_PATHS":"NO","SDKROOT":"iphoneos"}),
    compatibilityVersion="Xcode 14.0",developmentRegion="zh_CN",hasScannedForEncodings="0",
    knownRegions=["zh_CN","Base"],mainGroup=root,productRefGroup=products,projectDirPath="",projectRoot="",targets=[ref])
(project/"project.pbxproj").write_bytes(plistlib.dumps(dict(archiveVersion="1",classes={},
    objectVersion="56",objects=objects,rootObject=proj)))
scheme=project/"xcshareddata"/"xcschemes"/(target+".xcscheme")
scheme.parent.mkdir(exist_ok=True,parents=True)
scheme.write_text(f"""<?xml version="1.0" encoding="UTF-8"?>
<Scheme version="1.7" LastUpgradeVersion="1600">
  <BuildAction parallelizeBuildables="YES" buildImplicitDependencies="YES"><BuildActionEntries>
    <BuildActionEntry buildForTesting="YES" buildForRunning="YES" buildForProfiling="YES" buildForArchiving="YES" buildForAnalyzing="YES">
      <BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{ref}" BuildableName="{target}.app" BlueprintName="{target}" ReferencedContainer="container:{target}.xcodeproj"/>
    </BuildActionEntry>
  </BuildActionEntries></BuildAction>
  <LaunchAction buildConfiguration="Debug" />
  <ArchiveAction buildConfiguration="Release" revealArchiveInOrganizer="YES"/>
</Scheme>""")
