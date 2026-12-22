"""Read the Amount column from the open Calc sheet as JSON, for script/atspi_acceptance."""
import json
import sys

import uno

port = int(sys.argv[1])
local = uno.getComponentContext()
resolver = local.ServiceManager.createInstanceWithContext("com.sun.star.bridge.UnoUrlResolver", local)
context = resolver.resolve("uno:socket,host=127.0.0.1,port=%d;urp;StarOffice.ComponentContext" % port)
desktop = context.ServiceManager.createInstanceWithContext("com.sun.star.frame.Desktop", context)
sheet = desktop.CurrentComponent.Sheets.getByIndex(0)
print(json.dumps([int(sheet.getCellByPosition(1, row).getValue()) for row in range(1, 6)]))
