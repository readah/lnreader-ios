#!/usr/bin/env python3
"""Add a UI-test-only target to the runner's disposable product checkout."""
import hashlib, json, pathlib, plistlib, subprocess, sys, xml.etree.ElementTree as X
src, product = map(pathlib.Path, sys.argv[1:3])
pbx = product / "LNReader.xcodeproj/project.pbxproj"
p = json.loads(subprocess.check_output(["plutil","-convert","json","-o","-",str(pbx)]))
objs=p["objects"]; root=objs[p["rootObject"]]
app_id=next(x for x in root["targets"] if objs[x].get("productType")=="com.apple.product-type.application")
app=objs[app_id]
def ident(key):return hashlib.sha256(("ln.motion.qa."+key).encode()).hexdigest()[:24].upper()
def item(key, **kw):
    new=ident(key); assert new not in objs; objs[new]=kw; return new
group=objs[root["mainGroup"]]; product_group=objs[root["productRefGroup"]]
file=item("file",isa="PBXFileReference",lastKnownFileType="sourcecode.swift",path="MotionUITests.swift",sourceTree="<group>")
group["children"].append(file)
built=item("buildfile",isa="PBXBuildFile",fileRef=file)
source=item("sourcephase",isa="PBXSourcesBuildPhase",buildActionMask="2147483647",files=[built],runOnlyForDeploymentPostprocessing="0")
framework=item("frameworkphase",isa="PBXFrameworksBuildPhase",buildActionMask="2147483647",files=[],runOnlyForDeploymentPostprocessing="0")
resources=item("resourcesphase",isa="PBXResourcesBuildPhase",buildActionMask="2147483647",files=[],runOnlyForDeploymentPostprocessing="0")
prod=item("bundle",isa="PBXFileReference",explicitFileType="wrapper.cfbundle",includeInIndex="0",path="MotionUITests.xctest",sourceTree="BUILT_PRODUCTS_DIR")
product_group["children"].append(prod)
proxy=item("proxy",isa="PBXContainerItemProxy",containerPortal=p["rootObject"],proxyType="1",remoteGlobalIDString=app_id,remoteInfo=app["name"])
dep=item("dependency",isa="PBXTargetDependency",target=app_id,targetProxy=proxy)
cfg=[]
for c in ("Debug","Release"):
    cfg.append(item("config"+c,isa="XCBuildConfiguration",name=c,buildSettings={
        "PRODUCT_NAME":"$(TARGET_NAME)","PRODUCT_BUNDLE_IDENTIFIER":"com.lnreader.fixture.motion.uitests",
        "SWIFT_VERSION":"5.0","IPHONEOS_DEPLOYMENT_TARGET":"26.0","TARGETED_DEVICE_FAMILY":"1,2",
        "TEST_TARGET_NAME":"LNReader","GENERATE_INFOPLIST_FILE":"YES",
        "CODE_SIGN_STYLE":"Automatic","LD_RUNPATH_SEARCH_PATHS":"$(inherited) @executable_path/Frameworks @loader_path/Frameworks"}))
cfgs=item("configs",isa="XCConfigurationList",buildConfigurations=cfg,defaultConfigurationIsVisible="0",defaultConfigurationName="Debug")
test_id=item("target",isa="PBXNativeTarget",buildConfigurationList=cfgs,buildPhases=[source,framework,resources],
    buildRules=[],dependencies=[dep],name="MotionUITests",productName="MotionUITests",productReference=prod,productType="com.apple.product-type.bundle.ui-testing")
root["targets"].append(test_id)
root.setdefault("attributes",{}).setdefault("TargetAttributes",{})[test_id]={"CreatedOnToolsVersion":"26.0","TestTargetID":app_id}
with open(pbx,"wb") as f:plistlib.dump(p,f,sort_keys=False)
# This is a fixture composition of the production views, not the signed shipping app.
main=product/"LNReaderApp.swift"
old=main.read_text();assert old.count("@main")==1
main.write_text(old.replace("@main","",1)+"\n"+(src/"Fixture.swift").read_text())
(product/"MotionUITests.swift").write_bytes((src/"MotionUITests.swift").read_bytes())
scheme=X.Element("Scheme",LastUpgradeVersion="2600",version="1.7")
def node(parent,tag,**attrs):return X.SubElement(parent,tag,attrs)
def bref(parent,bid,name,build):
    return node(parent,"BuildableReference",BuildableIdentifier="primary",BlueprintIdentifier=bid,BuildableName=build,BlueprintName=name,ReferencedContainer="container:LNReader.xcodeproj")
ba=node(scheme,"BuildAction",parallelizeBuildables="YES",buildImplicitDependencies="YES")
entries=node(ba,"BuildActionEntries")
for bid,name,build in ((app_id,"LNReader","LNReader.app"),(test_id,"MotionUITests","MotionUITests.xctest")):
    e=node(entries,"BuildActionEntry",buildForTesting="YES",buildForRunning="YES" if bid==app_id else "NO",buildForProfiling="NO",buildForArchiving="NO",buildForAnalyzing="NO")
    bref(e,bid,name,build)
ta=node(scheme,"TestAction",buildConfiguration="Debug",selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB",selectedLauncherIdentifier="Xcode.DebuggerFoundation.Launcher.LLDB",shouldUseLaunchSchemeArgsEnv="YES")
ts=node(ta,"Testables"); tr=node(ts,"TestableReference",skipped="NO",parallelizable="NO");bref(tr,test_id,"MotionUITests","MotionUITests.xctest")
mac=node(ta,"MacroExpansion");bref(mac,app_id,"LNReader","LNReader.app")
sc=product/"LNReader.xcodeproj/xcshareddata/xcschemes/MotionQA.xcscheme";sc.parent.mkdir(parents=True,exist_ok=True)
X.ElementTree(scheme).write(sc,encoding="UTF-8",xml_declaration=True)
