"""Open Format > Rows > Height for row 1 of the open Calc sheet, or print that height, for script/atspi_acceptance."""
import sys

import uno

port, what = int(sys.argv[1]), sys.argv[2]
local = uno.getComponentContext()
resolver = local.ServiceManager.createInstanceWithContext("com.sun.star.bridge.UnoUrlResolver", local)
context = resolver.resolve("uno:socket,host=127.0.0.1,port=%d;urp;StarOffice.ComponentContext" % port)
desktop = context.ServiceManager.createInstanceWithContext("com.sun.star.frame.Desktop", context)
document = desktop.CurrentComponent
sheet = document.Sheets.getByIndex(0)
if what == "read":
    print(sheet.Rows.getByIndex(0).Height)
else:
    document.getCurrentController().select(sheet.getCellRangeByName("A1"))
    dispatch = context.ServiceManager.createInstanceWithContext("com.sun.star.frame.DispatchHelper", context)
    dispatch.executeDispatch(document.getCurrentController().Frame, ".uno:RowHeight", "", 0, ())
