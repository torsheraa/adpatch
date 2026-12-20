' Opens Spotify through the AdPatch agent. Arguments (e.g. --autostart --minimized) are passed on to Spotify.
Set sh = CreateObject("WScript.Shell")
Set fso = CreateObject("Scripting.FileSystemObject")
root = fso.GetParentFolderName(WScript.ScriptFullName)
a = ""
For i = 0 To WScript.Arguments.Count - 1
  a = a & " " & WScript.Arguments(i)
Next
sh.Run "powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File """ & root & "\agent.ps1"" -Launch -SpotifyArgs """ & Trim(a) & """", 0, False
