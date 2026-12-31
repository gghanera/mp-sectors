package mpsectors;

import arc.files.Fi;
import mindustry.Vars;
import mindustry.io.JsonIO;
import mindustry.io.SaveIO;
import mindustry.io.SaveMeta;
import mindustry.type.Sector;
import mindustry.world.WorldContext;

/**
 * Mindustry's shared {@link JsonIO#json} keeps its writer/parser state in instance fields, so two
 * threads using it at once (an HTTP handler reading campaign info while autosave/research writes
 * it) corrupt each other and throw. Every server-mod call goes through this one monitor, including
 * SaveIO.save/load/getMeta: those call JsonIO.json internally for the save header/rules chunk.
 */
public final class SafeJson{
    private SafeJson(){
    }

    public static String write(Object value){
        synchronized(JsonIO.json){
            return JsonIO.write(value);
        }
    }

    public static <T> T read(Class<T> type, String text){
        synchronized(JsonIO.json){
            return JsonIO.read(type, text);
        }
    }

    public static void save(Fi file){
        synchronized(JsonIO.json){
            SaveIO.save(file);
        }
    }

    public static void load(Fi file, WorldContext context){
        synchronized(JsonIO.json){
            SaveIO.load(file, context);
        }
    }

    public static SaveMeta getMeta(Fi file){
        synchronized(JsonIO.json){
            return SaveIO.getMeta(file);
        }
    }

    /** FileMapGenerator loads the sector map through SaveIO, which uses JsonIO internally too. */
    public static void loadSector(Sector sector){
        synchronized(JsonIO.json){
            Vars.world.loadSector(sector);
        }
    }
}
