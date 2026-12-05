import SwiftUI
import BricoloCore

@main
struct BricoloApp: App {
    @StateObject private var model = AppModel()
    var body: some Scene {
        WindowGroup {
            ContentView().environmentObject(model)
        }
        .defaultSize(width: 1320, height: 840)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button(L.t("À propos de Bricolo", "About Bricolo")) { showAbout() }
            }
        }
    }

    func showAbout() {
        let text = L.t("""
        Bricolo transforme une ou plusieurs photos d'un objet en plan de construction en briques et plaques : liste des pièces, couches et manuel.

        Tout fonctionne hors ligne : la base de pièces est embarquée.

        Données : bibliothèque de pièces LDraw (licence CC BY 4.0, ldraw.org) et base Rebrickable (rebrickable.com).
        Bricolo est un projet indépendant, non affilié au groupe LEGO®.
        """, """
        Bricolo turns one or more photos of an object into a brick-and-plate building plan: parts list, layers and manual.

        Everything runs offline: the parts database is built in.

        Data: LDraw parts library (CC BY 4.0, ldraw.org) and the Rebrickable database (rebrickable.com).
        Bricolo is an independent project, not affiliated with the LEGO® Group.
        """)
        NSApp.orderFrontStandardAboutPanel(options: [
            .credits: NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 11)]),
            .applicationName: "Bricolo",
        ])
    }
}
