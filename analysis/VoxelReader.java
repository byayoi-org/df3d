// Ghidra headless script. Pass PE RVAs for the voxel-resource consumers.
// @category df3d
import ghidra.app.decompiler.DecompInterface;
import ghidra.app.script.GhidraScript;
import ghidra.program.model.address.Address;
import ghidra.program.model.listing.Function;

public class VoxelReader extends GhidraScript {
    public void run() throws Exception {
        DecompInterface decompiler = new DecompInterface();
        decompiler.openProgram(currentProgram);
        try {
            for (String arg : getScriptArgs()) {
                Address at = currentProgram.getImageBase().add(Long.decode(arg));
                disassemble(at);
                Function fn = getFunctionAt(at);
                if (fn == null) fn = createFunction(at, null);
                if (fn == null) { println("Missing function at " + at); continue; }
                var result = decompiler.decompileFunction(fn, 60, monitor);
                if (result.decompileCompleted()) println(result.getDecompiledFunction().getC());
                else println(result.getErrorMessage());
            }
        } finally { decompiler.dispose(); }
    }
}
