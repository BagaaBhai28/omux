Unicode true
Name "Omux Windows Preview"
OutFile "${OUTPUT}"
InstallDir "$LOCALAPPDATA\Programs\Omux"
RequestExecutionLevel user
SetCompressor /SOLID zlib
ShowInstDetails show
ShowUninstDetails show
Page instfiles
UninstPage uninstConfirm
UninstPage instfiles

!define UninstallKey "Software\Microsoft\Windows\CurrentVersion\Uninstall\Omux"

!include FileFunc.nsh
Var UpdatePID
Function .onInit
  ${GetParameters} $0
  ${GetOptions} $0 "/UPDATEPID=" $UpdatePID
  StrCmp $UpdatePID "" done
  SetSilent silent
  System::Call 'kernel32::OpenProcess(i 0x100000, i 0, i $UpdatePID) p.r1'
  StrCmp $1 0 done
  System::Call 'kernel32::WaitForSingleObject(p r1, i 60000) i.r2'
  System::Call 'kernel32::CloseHandle(p r1)'
  StrCmp $2 0 done
  Abort
done:
FunctionEnd

Section "Install Omux"
  SetShellVarContext current
  SetOutPath "$INSTDIR"
  File /r "${PAYLOAD_FILES}"
  CreateShortCut "$SMPROGRAMS\Omux.lnk" "$INSTDIR\Omux.exe"
  WriteUninstaller "$INSTDIR\Uninstall Omux.exe"
  WriteRegStr HKCU "${UninstallKey}" "DisplayName" "Omux Windows Preview"
  WriteRegStr HKCU "${UninstallKey}" "DisplayVersion" "${VERSION}"
  WriteRegStr HKCU "${UninstallKey}" "Publisher" "Omux"
  WriteRegStr HKCU "${UninstallKey}" "InstallLocation" "$INSTDIR"
  WriteRegStr HKCU "${UninstallKey}" "DisplayIcon" "$INSTDIR\Omux.exe"
  WriteRegStr HKCU "${UninstallKey}" "UninstallString" '"$INSTDIR\Uninstall Omux.exe"'
  WriteRegDWORD HKCU "${UninstallKey}" "NoModify" 1
  WriteRegDWORD HKCU "${UninstallKey}" "NoRepair" 1
  StrCmp $UpdatePID "" +2
  Exec '"$INSTDIR\Omux.exe"'
SectionEnd

Section "Uninstall"
  ; Do not partially uninstall a running terminal host.
  IfFileExists "$INSTDIR\resources\omux-node.exe" 0 hostFree
  System::Call 'kernel32::CreateFileW(w "$INSTDIR\resources\omux-node.exe", i 0x40000000, i 0, p 0, i 3, i 0, p 0) p.r1'
  StrCmp $1 -1 hostBusy
  System::Call 'kernel32::CloseHandle(p r1)'
  Goto hostFree
hostBusy:
  MessageBox MB_OK|MB_ICONEXCLAMATION "Reopen Omux and choose End sessions and quit before uninstalling." /SD IDOK
  SetErrorLevel 1
  Abort
hostFree:
  SetShellVarContext current
  !include "${MANIFEST}"
  Delete "$SMPROGRAMS\Omux.lnk"
  DeleteRegKey HKCU "${UninstallKey}"
  Delete "$INSTDIR\Uninstall Omux.exe"
  RMDir "$INSTDIR"
SectionEnd
