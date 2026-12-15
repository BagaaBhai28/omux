"""Prepare a managed x64 layout for Microsoft MakeAppx. Requires Pillow."""
import argparse
import json
import re
from pathlib import Path
from xml.sax.saxutils import escape, quoteattr
from PIL import Image

def prepare(layout, name, publisher, display):
    if not re.fullmatch(r'[A-Za-z0-9.-]{3,50}', name) or not publisher.startswith("CN=") or not display.strip():
        raise ValueError("Use the Product identity values from Partner Center")
    meta = json.loads((layout / "resources/app/package.json").read_text())
    if not meta.get("managed") or meta.get("updateKey") or not (layout / "Omux.exe").is_file():
        raise ValueError("Only self-update-disabled layouts may enter the Store")
    version = meta["version"]
    if not re.fullmatch(r'\d+\.\d+\.\d+',version):
        raise ValueError("Expected a stable version")
    # Windows Store requires a nonzero major version and reserves the last field.
    major, minor, patch = map(int,version.split('.'))
    store_version = f"{major+1}.{minor}.{patch}.0"
    assets = layout / "Assets"
    assets.mkdir(exist_ok=True)
    with Image.open(layout / "resources/app/dist/omux-icon.png") as logo:
        for size in (44, 50, 150):
            logo.convert("RGBA").resize((size, size),Image.Resampling.LANCZOS).save(assets / f"Logo{size}.png")
    manifest = f'''<?xml version="1.0" encoding="utf-8"?>
<Package xmlns="http://schemas.microsoft.com/appx/manifest/foundation/windows10"
 xmlns:uap="http://schemas.microsoft.com/appx/manifest/uap/windows10"
 xmlns:rescap="http://schemas.microsoft.com/appx/manifest/foundation/windows10/restrictedcapabilities"
 IgnorableNamespaces="uap rescap">
 <Identity Name={quoteattr(name)} Publisher={quoteattr(publisher)} Version="{store_version}" ProcessorArchitecture="x64"/>
 <Properties>
  <DisplayName>Omux</DisplayName>
  <PublisherDisplayName>{escape(display)}</PublisherDisplayName>
  <Logo>Assets\\Logo50.png</Logo>
 </Properties>
 <Resources><Resource Language="en-us"/></Resources>
 <Dependencies><TargetDeviceFamily Name="Windows.Desktop" MinVersion="10.0.22000.0" MaxVersionTested="10.0.26100.0"/></Dependencies>
 <Applications>
  <Application Id="Omux" Executable="Omux.exe" EntryPoint="Windows.FullTrustApplication">
   <uap:VisualElements DisplayName="Omux" Description="Terminal workspaces and mobile access"
     Square150x150Logo="Assets\\Logo150.png" Square44x44Logo="Assets\\Logo44.png" BackgroundColor="transparent"/>
   <Extensions><uap:Extension Category="windows.protocol"><uap:Protocol Name="app.omux.desktop"/></uap:Extension></Extensions>
  </Application>
 </Applications>
 <Capabilities><rescap:Capability Name="runFullTrust"/></Capabilities>
</Package>'''
    (layout / "AppxManifest.xml").write_text(manifest, encoding='utf-8')

if __name__ == "__main__":
    parser=argparse.ArgumentParser()
    parser.add_argument("layout",type=Path)
    for arg in ("name","publisher","display"):
        parser.add_argument("--"+arg,required=True)
    prepare(**vars(parser.parse_args()))
