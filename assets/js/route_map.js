import * as L from "../vendor/leaflet.js";

// Vue par defaut : Paris au centre, a l'echelle de la ville. On ne cadre pas
// automatiquement sur l'ensemble des traces — une seule sortie en vacances
// dezoomerait toute la carte. L'athlete court ici ; c'est ici qu'elle s'ouvre.
const PARIS = [48.8566, 2.3522];
const CITY_ZOOM = 12;

// Carte d'ensemble de tous les parcours, sur fond OpenStreetMap.
//
// Pas de couche de chaleur dediee : chaque sortie est une polyligne volt peu
// opaque, et c'est leur recouvrement qui fait la chaleur. La ou l'athlete passe
// souvent, les traits s'additionnent et le trace ressort ; une rue courue une
// seule fois reste pale. Ca evite une dependance de plus pour un rendu qui dit
// la meme chose.
//
// Comme pour la carte d'une seance, Leaflet est servi en local et seules les
// tuiles viennent d'OpenStreetMap, d'ou l'attribution.
export const RouteMap = {
  mounted() {
    this.render();
  },

  updated() {
    this.destroy();
    this.render();
  },

  destroyed() {
    this.destroy();
  },

  destroy() {
    if (this.map) {
      this.map.remove();
      this.map = null;
    }
  },

  render() {
    const routes = this.readRoutes();
    if (routes.length === 0) return;

    this.map = L.map(this.el, {
      zoomControl: true,
      attributionControl: true,
      scrollWheelZoom: false,
    }).setView(PARIS, CITY_ZOOM);

    L.tileLayer("https://tile.openstreetmap.org/{z}/{x}/{y}.png", {
      maxZoom: 18,
      attribution: '&copy; <a href="https://www.openstreetmap.org/copyright">OpenStreetMap</a>',
    }).addTo(this.map);

    const group = L.featureGroup();

    // La page segments reutilise le hook : peu de traces, chacun a nommer,
    // donc un trait epais et opaque et le numero du segment a son depart.
    const style = this.el.dataset;
    const weight = Number(style.weight || 2);
    const opacity = Number(style.opacity || 0.25);
    const labelled = style.labels === "true";

    routes.forEach((points, index) => {
      if (!points || points.length < 2) return;

      const line = L.polyline(points, {
        color: "#c6f432",
        weight,
        // Faible opacite par defaut : une sortie seule reste discrete, dix
        // superposees saturent le trait.
        opacity,
        lineJoin: "round",
        lineCap: "round",
      }).addTo(group);

      if (labelled) {
        line.bindTooltip(String(index + 1), {
          permanent: true,
          direction: "center",
          className: "segment-label",
        });
      }
    });

    group.addTo(this.map);
  },

  readRoutes() {
    try {
      return JSON.parse(this.el.dataset.routes || "[]");
    } catch {
      return [];
    }
  },
};
