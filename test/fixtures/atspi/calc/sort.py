"""Select a range in the open Calc sheet and open Data > Sort, for script/atspi_acceptance."""
import sys
import time

import uno

port = int(sys.argv[1])
local = uno.getComponentContext()
resolver = local.ServiceManager.createInstanceWithContext("com.sun.star.bridge.UnoUrlResolver", local)
context = resolver.resolve("uno:socket,host=127.0.0.1,port=%d;urp;StarOffice.ComponentContext" % port)
desktop = context.ServiceManager.createInstanceWithContext("com.sun.star.frame.Desktop", context)
document = desktop.CurrentComponent
controller = document.getCurrentController()
controller.select(document.Sheets.getByIndex(0).getCellRangeByName("A1:D19"))
time.sleep(0.4)
dispatch = context.ServiceManager.createInstanceWithContext("com.sun.star.frame.DispatchHelper", context)
dispatch.executeDispatch(controller.Frame, ".uno:DataSort", "", 0, ())
print("opened")
