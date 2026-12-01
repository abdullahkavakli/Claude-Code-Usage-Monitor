' Starts the Claude Monitor tray icon without showing a console window.
' Double-click this file. To stop it, click the tray icon and choose the last menu item.
Set fso = CreateObject("Scripting.FileSystemObject")
Set shell = CreateObject("WScript.Shell")
folder = fso.GetParentFolderName(WScript.ScriptFullName)
shell.Run "powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File """ & folder & "\tray.ps1""", 0, False
