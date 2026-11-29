#!/bin/bash
flutter build ios --release --no-codesign
cd build/ios/iphoneos
rm -rf Payload
mkdir Payload
mv Runner.app/ Payload
zip -qq -r -9 FiveStar.ipa Payload
mv FiveStar.ipa ../../..
cd ../../..
