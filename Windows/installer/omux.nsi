Unicode true
SetCompressor /SOLID zlib
!include "FileFunc.nsh"
!include "LogicLib.nsh"
!include "StrFunc.nsh"

${StrCase}
${StrStr}
${UnStrCase}
${UnStrStr}

Name "Omux Windows Preview"
OutFile "${OUTPUT}"
InstallDir "$LOCALAPPDATA\Programs\Omux"
RequestExecutionLevel user
ShowInstDetails show
ShowUninstDetails show
Page instfiles
UninstPage uninstConfirm
UninstPage instfiles

!define UninstallKey "Software\Microsoft\Windows\CurrentVersion\Uninstall\Omux"

Var RegisteredInstall
Var InstallParent
Var Transaction
Var PendingShortcut
Var FailureMessage
Var FailureExit
Var UpdatePID

!macro IfOmuxDirectory DIRECTORY
  System::Call 'kernel32::GetFileAttributesW(w "${DIRECTORY}") i.r0'
  IntOp $0 $0 & 0x410
  ${If} $0 = 0x10
!macroend

!include "${MANIFEST}"

Function .onInit
  ${GetParameters} $0
  ${GetOptions} $0 "/UPDATEPID=" $UpdatePID
  StrCmp $UpdatePID "" updaterFinished
  SetSilent silent
  System::Call 'kernel32::OpenProcess(i 0x100000, i 0, i $UpdatePID) p.r1'
  StrCmp $1 0 updaterFinished
  System::Call 'kernel32::WaitForSingleObject(p r1, i 60000) i.r2'
  System::Call 'kernel32::CloseHandle(p r1)'
  StrCmp $2 0 updaterFinished
  Abort
updaterFinished:
  ClearErrors
  SetShellVarContext current
  System::Call 'kernel32::CreateMutexW(p 0, i 0, w "Local\OmuxWindowsPreviewSetup") p.r0 ?e'
  Pop $1
  ${If} $0 = 0
  ${OrIf} $1 = 183
    MessageBox MB_OK|MB_ICONSTOP "Close the other Omux setup window and try again." /SD IDOK
    SetErrorLevel 10
    Quit
  ${EndIf}

  ReadRegStr $RegisteredInstall HKCU "${UninstallKey}" "InstallLocation"
  StrCmp $RegisteredInstall "" fresh
  GetFullPathName $INSTDIR "$RegisteredInstall"
  StrCpy $RegisteredInstall $INSTDIR
  ReadRegStr $0 HKCU "${UninstallKey}" "Publisher"
  StrCmp $0 "Omux" 0 unmanaged
  ReadRegStr $0 HKCU "${UninstallKey}" "UninstallString"
  StrCmp $0 '"$INSTDIR\Uninstall Omux.exe"' 0 unmanaged
  IfFileExists "$INSTDIR\Omux.exe" 0 unmanaged
  IfFileExists "$INSTDIR\Uninstall Omux.exe" 0 unmanaged
  IfFileExists "$INSTDIR\resources\app\package.json" 0 unmanaged
  !insertmacro IfOmuxDirectory "$INSTDIR"
    StrCmp $INSTDIR "$APPDATA\Omux" unmanaged
    Return
  ${EndIf}
  Goto unmanaged

  fresh:
    EnumRegValue $0 HKCU "${UninstallKey}" 0
    StrCmp $0 "" 0 unmanaged
    ; The NSIS path helper requires the final path component to exist.
    System::Call 'kernel32::GetFullPathNameW(w "$INSTDIR", i ${NSIS_MAX_STRLEN}, w .r0, p 0) i.r1'
    ${If} $1 = 0
    ${OrIf} $1 >= ${NSIS_MAX_STRLEN}
      Goto unmanaged
    ${EndIf}
    StrCpy $INSTDIR $0
    StrCmp $INSTDIR "$APPDATA\Omux" unmanaged
    IfFileExists "$INSTDIR" unmanaged
    IfFileExists "$SMPROGRAMS\Omux.lnk" unmanaged
    Return

  unmanaged:
    MessageBox MB_OK|MB_ICONSTOP "Setup could not verify the Omux installation. If a previous setup was interrupted, restore the previous installation using the Windows preview guide, then try again." /SD IDOK
    SetErrorLevel 11
    Quit
FunctionEnd

Function WaitForOmuxExit
  retry:
    nsExec::ExecToStack /TIMEOUT=10000 '"$SYSDIR\tasklist.exe" /FI "IMAGENAME eq Omux.exe" /FO CSV /NH'
    Pop $0
    Pop $1
    StrCmp $0 "0" check_output
    MessageBox MB_OK|MB_ICONSTOP "Setup could not check whether Omux is running. Close Omux and try setup again." /SD IDOK
    SetErrorLevel 1
    SetErrors
    Return

  check_output:
    ${StrCase} $1 $1 "L"
    ${StrStr} $2 $1 '"omux.exe"'
    StrCmp $2 "" closed
    MessageBox MB_RETRYCANCEL|MB_ICONEXCLAMATION "Omux is still running. Quit Omux to finish setup, then choose Retry." /SD IDCANCEL IDRETRY retry
    SetErrorLevel 2
    SetErrors
    Return

  closed:
    ClearErrors
FunctionEnd

Function WriteFreshRegistration
  WriteRegStr HKCU "${UninstallKey}" "DisplayName" "Omux Windows Preview"
  WriteRegStr HKCU "${UninstallKey}" "Publisher" "Omux"
  WriteRegStr HKCU "${UninstallKey}" "InstallLocation" "$INSTDIR"
  WriteRegStr HKCU "${UninstallKey}" "DisplayIcon" "$INSTDIR\Omux.exe"
  WriteRegStr HKCU "${UninstallKey}" "UninstallString" '"$INSTDIR\Uninstall Omux.exe"'
  WriteRegDWORD HKCU "${UninstallKey}" "NoModify" 1
  WriteRegDWORD HKCU "${UninstallKey}" "NoRepair" 1
FunctionEnd

Function CleanStaging
  SetOutPath "$InstallParent"
  StrCmp $PendingShortcut "" +2
    Delete "$PendingShortcut"
  StrCmp $Transaction "" done
  !insertmacro IfOmuxDirectory "$Transaction\new"
    !insertmacro RemoveOmuxPayload "$Transaction\new"
    Delete "$Transaction\new\Uninstall Omux.exe"
    RMDir "$Transaction\new"
  ${EndIf}
  RMDir "$Transaction"
  done:
FunctionEnd

Section "Install Omux"
  ${GetParent} "$INSTDIR" $InstallParent
  StrCmp $RegisteredInstall "" stage
  Call WaitForOmuxExit
  IfErrors cancel

  stage:
    StrCpy $FailureExit 20
    StrCpy $FailureMessage "Setup could not stage the Omux files. No installed files were replaced."
    ClearErrors
    CreateDirectory "$InstallParent"
    IfErrors failed
    StrCpy $FailureExit 21
    System::Call 'kernel32::GetCurrentProcessId() i.r0'
    StrCpy $Transaction "$InstallParent\Omux.setup-$0"
    System::Call 'kernel32::CreateDirectoryW(w "$Transaction", p 0) i.r1'
    ${If} $1 = 0
      StrCpy $Transaction ""
      Goto failed
    ${EndIf}
    StrCpy $FailureExit 22
    ClearErrors
    SetOutPath "$Transaction\new"
    IfErrors failed
    StrCpy $FailureExit 23
    File /r "${PAYLOAD_FILES}"
    IfErrors failed
    StrCpy $FailureExit 24
    WriteUninstaller "$Transaction\new\Uninstall Omux.exe"
    IfErrors failed
    SetOutPath "$InstallParent"

    StrCmp $RegisteredInstall "" activate
    Call WaitForOmuxExit
    IfErrors cancel
    ; A shell or scanner can briefly hold files after the app exits.
    ; Never replace an existing backup or move across volumes.
    StrCpy $3 40
  move_previous:
    System::Call 'kernel32::MoveFileExW(w "$INSTDIR", w "$Transaction\previous", i 0) i.r0 ?e'
    Pop $1
    StrCmp $0 0 +2
      Goto activate
    ; Access denied, sharing violation or lock violation. Bound the wait to 10s.
    ${If} $1 == 5
    ${OrIf} $1 == 32
    ${OrIf} $1 == 33
      ${If} $3 > 0
        IntOp $3 $3 - 1
        Sleep 250
        Goto move_previous
      ${EndIf}
    ${EndIf}
    ; Preserve the failure stage in the high word for silent installs.
    IntOp $FailureExit $1 | 0x000D0000
    StrCpy $FailureMessage "Setup could not move the previous installation (Windows error $1). Close Omux and try again."
    DetailPrint "$FailureMessage"
    Goto failed

  activate:
    StrCpy $FailureExit 14
    StrCpy $FailureMessage "Setup could not activate the replacement. The previous installation, if any, is still available at its original location."
    ClearErrors
    !ifdef OMUX_TEST_FAIL_ACTIVATION
      StrCpy $FailureExit 3
      SetErrors
    !else
      Rename "$Transaction\new" "$INSTDIR"
    !endif
    IfErrors restore_previous

    StrCpy $FailureExit 15
    StrCpy $FailureMessage "Setup could not update the Start menu shortcut. The previous installation, if any, was restored."
    SetOutPath "$INSTDIR"
    ClearErrors
    CreateDirectory "$SMPROGRAMS"
    IfErrors undo_activation
    GetTempFileName $PendingShortcut "$SMPROGRAMS"
    IfErrors undo_activation
    Delete "$PendingShortcut"
    StrCpy $PendingShortcut "$PendingShortcut.lnk"
    CreateShortCut "$PendingShortcut" "$INSTDIR\Omux.exe"
    IfErrors undo_activation
    System::Call 'kernel32::MoveFileExW(w "$PendingShortcut", w "$SMPROGRAMS\Omux.lnk", i 1) i.r0'
    ${If} $0 = 0
      Goto undo_activation
    ${EndIf}
    StrCpy $PendingShortcut ""
    StrCpy $FailureExit 16
    StrCpy $FailureMessage "Setup could not update the uninstall entry. The previous installation, if any, was restored."
    ClearErrors
    StrCmp $RegisteredInstall "" 0 +2
      Call WriteFreshRegistration
    WriteRegStr HKCU "${UninstallKey}" "DisplayVersion" "${VERSION}"
    IfErrors undo_registration

    SetOutPath "$InstallParent"
    !insertmacro IfOmuxDirectory "$Transaction\previous"
      !insertmacro RemoveOmuxPayload "$Transaction\previous"
      Delete "$Transaction\previous\Uninstall Omux.exe"
      RMDir "$Transaction\previous"
    ${EndIf}
    IfFileExists "$Transaction\previous\*.*" 0 finish
      ${GetFileName} "$Transaction" $0
      DetailPrint "Previously installed files outside this package were preserved in $0\previous."
  finish:
    Call CleanStaging
    Goto done

  undo_registration:
    StrCmp $RegisteredInstall "" 0 undo_activation
    DeleteRegKey HKCU "${UninstallKey}"
    Delete "$SMPROGRAMS\Omux.lnk"

  undo_activation:
    SetOutPath "$InstallParent"
    ClearErrors
    Rename "$INSTDIR" "$Transaction\new"
    IfErrors recovery_required

  restore_previous:
    StrCmp $RegisteredInstall "" failed
    ClearErrors
    Rename "$Transaction\previous" "$INSTDIR"
    IfErrors recovery_required

  failed:
    Call CleanStaging
    MessageBox MB_OK|MB_ICONSTOP "$FailureMessage" /SD IDOK
    SetErrorLevel $FailureExit
    Quit

  cancel:
    StrCmp $Transaction "" +2
      Call CleanStaging
    Quit

  recovery_required:
    ${GetFileName} "$Transaction" $0
    MessageBox MB_OK|MB_ICONSTOP "Setup could not finish restoring Omux. See the Windows preview guide for recovery from $0." /SD IDOK
    SetErrorLevel 17
    Quit

  done:
    StrCmp $UpdatePID "" leave
    SetOutPath "$INSTDIR"
    Exec '"$INSTDIR\Omux.exe"'
  leave:
SectionEnd

Section "Uninstall"
  ; Refuse before removing any files if a terminal host is running or the check fails.
  IfFileExists "$INSTDIR\resources\omux-node.exe" 0 hostFree
  nsExec::ExecToStack /TIMEOUT=10000 '"$SYSDIR\tasklist.exe" /FI "IMAGENAME eq omux-node.exe" /FO CSV /NH'
  Pop $0
  Pop $1
  StrCmp $0 "0" 0 hostBusy
  ${UnStrCase} $1 $1 "L"
  ${UnStrStr} $2 $1 '"omux-node.exe"'
  StrCmp $2 "" 0 hostBusy
  ; ConPTY or a scanner can briefly hold the image after the host exits.
  StrCpy $2 40
retryHost:
  System::Call 'kernel32::CreateFileW(w "$INSTDIR\resources\omux-node.exe", i 0x40000000, i 0, p 0, i 3, i 0, p 0) p.r1'
  StrCmp $1 -1 0 acquired
  IntOp $2 $2 - 1
  StrCmp $2 0 hostBusy
  Sleep 200
  Goto retryHost
acquired:
  System::Call 'kernel32::CloseHandle(p r1)'
  Goto hostFree
hostBusy:
  MessageBox MB_OK|MB_ICONEXCLAMATION "Reopen Omux and choose End sessions and quit before uninstalling." /SD IDOK
  SetErrorLevel 1
  Abort
hostFree:
  SetShellVarContext current
  !insertmacro RemoveOmuxPayload "$INSTDIR"
  ReadRegStr $0 HKCU "${UninstallKey}" "InstallLocation"
  StrCmp $0 "$INSTDIR" 0 +3
    Delete "$SMPROGRAMS\Omux.lnk"
    DeleteRegKey HKCU "${UninstallKey}"
  Delete "$INSTDIR\Uninstall Omux.exe"
  RMDir "$INSTDIR"
SectionEnd
