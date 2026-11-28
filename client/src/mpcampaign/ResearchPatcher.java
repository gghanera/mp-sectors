package mpcampaign;

import arc.Core;
import arc.Events;
import arc.input.KeyCode;
import arc.scene.Element;
import arc.scene.event.InputEvent;
import arc.scene.event.InputListener;
import arc.scene.ui.layout.Table;
import arc.struct.Seq;
import arc.util.Log;
import arc.util.Nullable;
import mindustry.Vars;
import mindustry.content.TechTree.TechNode;
import mindustry.ctype.UnlockableContent;
import mindustry.game.EventType.ClientLoadEvent;
import mindustry.game.EventType.ClientServerConnectEvent;
import mindustry.game.EventType.Trigger;
import mindustry.game.EventType.WorldLoadEvent;
import mindustry.gen.Call;
import mindustry.type.ItemStack;
import mindustry.ui.dialogs.ResearchDialog;

/**
 * Multiplayer research: a guest gets a working tech tree, not only the host.
 *
 * A client has no stock way to ask the server to research anything: research lives in
 * {@code Rules.researched} and {@code Call.researched} is server -> client only. The stock
 * restriction is in package-private UI code, so a click on a node is caught here and sent over the
 * stock chat-command channel. The server half is the campaign mod's {@code /anyresearch} handler
 * (mp-sectors ResearchServer), which applies the vanilla objectives, prerequisites and item cost.
 *
 * This used to be the standalone any-research mod. It is merged here so campaign players install
 * one mod; the server half has always lived in mp-sectors, so nothing is registered twice.
 */
public class ResearchPatcher{

    /** Handshake value understood by ResearchServer; keep the two literals in sync. */
    private static final String token = "anyresearch-8q2f7";

    private static boolean installed;
    private static boolean patched;

    /** One request per node per second: a stuck click used to send a chat command every frame. */
    private static String lastRequestNode = "";
    private static long lastRequestTime;

    private static @Nullable Table reqRows;

    public static void install(){
        if(installed) return;
        installed = true;

        //the standalone mod patches the same view; two listeners would send two requests per click
        if(Vars.mods != null && Vars.mods.locateMod("any-research") != null){
            Log.warn("[mp-campaign] any-research is also installed; remove it, its research patch is built in now");
            return;
        }

        Events.on(ClientLoadEvent.class, e -> patchTree());
        Events.on(ClientServerConnectEvent.class, e -> patchTree());
        Events.on(WorldLoadEvent.class, e -> patchTree());
        Events.run(Trigger.update, ResearchPatcher::updateNodeInfo);
    }

    /** Makes tech tree nodes clickable for a guest; the host already has the stock behaviour. */
    private static void patchTree(){
        if(patched || Vars.ui == null || Vars.ui.research == null || Vars.ui.research.view == null) return;

        Vars.ui.research.view.addCaptureListener(new InputListener(){
            @Override
            public boolean touchDown(InputEvent event, float x, float y, int pointer, KeyCode button){
                //the host researches natively; only guests need this
                if(!Vars.net.client() || button != KeyCode.mouseLeft) return false;

                Element hit = Core.scene.hit(event.stageX, event.stageY, true);
                while(hit != null && !(hit.userObject instanceof TechNode)) hit = hit.parent;
                if(hit == null) return false;

                TechNode node = (TechNode)hit.userObject;
                //already researched on this server - let the stock click handler show its info
                if(node.content.unlockedHost()) return false;

                //debounce: a held click or a double click must not flood the chat command channel
                long now = System.currentTimeMillis();
                if(node.content.name.equals(lastRequestNode) && now - lastRequestTime < 1000L) return true;
                lastRequestNode = node.content.name;
                lastRequestTime = now;

                Log.info("[mp-campaign] requesting @ from the server.", node.content.name);
                Call.sendChatMessage("/anyresearch " + token + " " + node.content.name);
                return true;
            }
        });

        patched = true;
        Log.info("[mp-campaign] tech tree patched for multiplayer research.");
    }

    /**
     * A guest never sees what a locked node costs: the stock dialog prints "@locked" instead of the
     * requirement list when connected to a server. Draw those numbers next to it ourselves, straight
     * from the node's static requirements, so nothing can go stale.
     */
    private static void updateNodeInfo(){
        if(Vars.ui == null || !Vars.net.client() || Vars.ui.research == null) return;

        ResearchDialog dialog = Vars.ui.research;
        if(!dialog.isShown() || dialog.view == null || dialog.view.infoTable == null) return;

        TechNode hovered = null;
        if(dialog.view.hoverNode != null && dialog.view.hoverNode.userObject instanceof TechNode node){
            hovered = node;
        }

        if(hovered == null || hovered.content.unlockedHost() || hovered.requirements.length == 0){
            if(reqRows != null && reqRows.parent != null) reqRows.remove();
            return;
        }

        //the stock dialog rebuilds its info table on every hover change, dropping our rows with it
        if(reqRows == null) reqRows = new Table();
        if(reqRows.parent != dialog.view.infoTable){
            Seq<String> needs = new Seq<>();
            for(ItemStack req : hovered.requirements){
                needs.add(label(req.item) + " " + req.amount);
            }

            reqRows.clear();
            reqRows.add("[lightgray]Нужно: " + String.join(", ", needs)).left();
            dialog.view.infoTable.row();
            dialog.view.infoTable.add(reqRows).left().pad(6f);
        }
    }

    private static String label(UnlockableContent content){
        String localized = content.localizedName;
        return localized == null || localized.contains(".") ? content.name : localized;
    }
}
