from __future__ import annotations

import logging
import random
from typing import Any, TYPE_CHECKING
from uuid import UUID

from game.ato.flighttype import FlightType
from game.debriefing import (
    UNKNOWN_UNIT_TYPE,
    Debriefing,
    ReportedSiteReport,
    ReportedUnitObservation,
    TargetedSortie,
)
from game.ground_forces.combat_stance import CombatStance
from game.missiongenerator.interceptattrition import (
    fielded_qra_by_squadron,
    reconcile_intercept_losses,
)
from game.profiling import logged_duration
from game.squadrons import Pilot
from game.squadrons.csarservice import CsarService
from game.squadrons.downedpilot import DownedPilot
from game.squadrons.squadron import Squadron
from game.theater import ControlPoint
from game.unitmap import UnitMap
from .front_line_resolution import resolve_front_line
from .gameupdateevents import GameUpdateEvents
from ..ato.airtaaskingorder import AirTaskingOrder
from ..intel import SiteIntel, SiteObservation, UnitObservation

if TYPE_CHECKING:
    from game.ato.flight import Flight

    from ..game import Game


class MissionResultsProcessor:
    def __init__(self, game: Game) -> None:
        self.game = game

    def commit(self, debriefing: Debriefing, events: GameUpdateEvents) -> None:
        with logged_duration("Committing mission results"):
            # Per-turn scratch for the debriefing report, so last turn's prisoners
            # don't show up again.
            self.game.pilots_captured_this_turn.clear()
            # Resolve rescues before processing losses so a pilot rescued this
            # mission is not also reprocessed as a fresh loss. Delivered
            # same-turn ejectees are passed to the loss handler, which skips
            # their pilot fate but still counts the airframe.
            with logged_duration("commit_csar_results"):
                delivered = self.commit_csar_results(debriefing)
            with logged_duration("commit_air_losses"):
            with logged_duration("commit_air_losses"):
                self.commit_air_losses(debriefing, delivered)
            with logged_duration("commit_intercept_losses"):
                self.commit_intercept_losses(debriefing)
            with logged_duration("commit_pilot_experience"):
                self.commit_pilot_experience()
            with logged_duration("commit_front_line_losses"):
                self.commit_front_line_losses(debriefing)
            with logged_duration("commit_motorpool_losses"):
                self.commit_motorpool_losses(debriefing, events)
            with logged_duration("commit_convoy_losses"):
                self.commit_convoy_losses(debriefing)
            with logged_duration("commit_cargo_ship_losses"):
                self.commit_cargo_ship_losses(debriefing)
            with logged_duration("commit_airlift_losses"):
                self.commit_airlift_losses(debriefing)
            with logged_duration("commit_ground_losses"):
                self.commit_ground_losses(debriefing, events)
            with logged_duration("commit_damaged_runways"):
                self.commit_damaged_runways(debriefing)
            # Score the front line before capturing bases: casualty_count
            # attributes a dead front-line unit to its origin CP regardless of
            # side, so a base's defenders (origin == that base) would be
            # miscounted as the new owner's casualties once a capture flips
            # ownership, turning a win into a defeat.
            with logged_duration("commit_front_line_battle_impact"):
                self.commit_front_line_battle_impact(debriefing, events)
            with logged_duration("commit_captures"):
                self.commit_captures(debriefing, events)
            with logged_duration("commit_recon_reporting"):
                self.commit_recon_reporting(debriefing)
            with logged_duration("commit_collateral"):
                self.commit_collateral(debriefing)
            with logged_duration("record_carcasses"):
                self.record_carcasses(debriefing)

    def commit_csar_results(self, debriefing: Debriefing) -> set[int]:
        """Returns rescued downed pilots to recovery (hybrid resolution).

        Ops.CSAR pickups reported in state.json are authoritative for any flight
        that was actually in the mission. The fallback -- a surviving AI CSAR
        flight counts as having rescued its target -- covers only flights the
        simulation resolved before the .miz was generated, which had no chance to
        report anything.

        Crediting a flown flight the mission did not confirm would also make the
        debrief disagree with the in-progress screen, which is rendered before
        this runs and so can never see a fallback rescue.

        Returns the set of same-turn ejectee pilot identities (``id(pilot)``)
        whom the mission delivered home, for the loss handler to skip (pilot
        fate only).
        """
        delivered = self._resolve_delivered_same_turn_ejectees(debriefing)
        csar = CsarService(self.game)
        rescued: set[DownedPilot] = set()

        # Flights that made it into the generated mission. Anything here had a
        # chance to be reported by Ops.CSAR, so its silence means it did not
        # complete the pickup.
        flown = {entry.flight for entry in debriefing.unit_map.aircraft.values()}

        # Authoritative: pilots confirmed rescued in-mission by Ops.CSAR.
        for uuid_str in debriefing.state_data.rescued_pilot_ids:
            try:
                downed = self.game.db.downed_pilots.get(UUID(uuid_str))
            except (KeyError, ValueError):
                logging.warning(f"Ignoring unknown rescued pilot id {uuid_str}")
                continue
            rescued.add(downed)

        # Fallback: AI-flown CSAR flights that reached the pilot and survived.
        for coalition in self.game.coalitions:
            for package in coalition.ato.packages:
                for flight in package.flights:
                    if flight.flight_type is not FlightType.CSAR:
                        continue
                    target = flight.package.target
                    if not isinstance(target, DownedPilot) or target in rescued:
                        continue
                    if flight.client_count > 0:
                        # Player-flown: only the Ops.CSAR result counts, so an
                        # unflown or botched player CSAR correctly fails.
                        continue
                    if flight in flown:
                        # It flew, so Ops.CSAR had its say. Not reported means not
                        # rescued.
                        continue
                    if debriefing.air_losses.surviving_flight_members(flight) > 0:
                        # Worth saying out loud: this credits a rescue the mission
                        # never confirmed, and it is the only reason the debrief
                        # can show more rescues than the in-progress screen did.
                        logging.info(
                            "Crediting %s to surviving AI CSAR flight %s, which "
                            "the simulation resolved before the mission was "
                            "generated.",
                            target.pilot.name,
                            flight,
                        )
                        rescued.add(target)

        for downed in rescued:
            # Record before rescuing: csar.rescue removes the pilot from the db,
            # and the debriefing windows read this to report the recovery.
            debriefing.record_rescue(downed)
            csar.rescue(downed)
        return delivered

    def _resolve_delivered_same_turn_ejectees(self, debriefing: Debriefing) -> set[int]:
        """Returns the pilots whom the mission delivered home.

        Ops.CSAR can rescue people who ejected mid-mission: OpsCSAR.lua exports
        ``csar_rescued_details`` naming the aircraft each delivered survivor came
        from. Without this, the loss processor would also run for that aircraft
        and place the pilot on the map as a brand-new downed pilot -- asking the
        player to rescue someone they already brought home.

        The pilot-fate half of the loss handler skips these pilots (see
        :meth:`_process_lost_pilot`); airframe accounting does not. The confirmed
        delivery identity is authoritative -- not the pilot's status, since a
        zero-turn recovery returns them to Active immediately.

        Keyed by ``id(pilot)`` (the same identity the ejection positions use),
        because Pilot is an unhashable dataclass.

        A detail is trusted only when the state also reports that UUID rescued
        AND records an ejection for that aircraft. A detail alone cannot bench a
        pilot whose aircraft returned safely.

        Each confirmed delivery enters recovery with the configured player/AI
        turn count before their identity is returned, so the pilot misses the
        turns a delivered survivor should miss.
        """
        rescued_ids = {
            uuid_str.lower() for uuid_str in debriefing.state_data.rescued_pilot_ids
        }
        ejected_units = debriefing.state_data.ejected_unit_names
        delivered: set[int] = set()
        csar = CsarService(self.game)
        for _uuid_str, ejectee_unit in debriefing.state_data.rescued_ejectees.items():
            # Two shapes of confirmation. A UUID key is a preplaced pilot and
            # must also appear in csar_rescued. A non-UUID key is a dynamic
            # survivor group name, which OpsCSAR exports only at the actual
            # delivery transition -- the detail is itself the confirmation.
            try:
                UUID(_uuid_str)
                is_preplaced = True
            except ValueError:
                is_preplaced = False
            if is_preplaced and _uuid_str.lower() not in rescued_ids:
                logging.warning(
                    "Rescue detail for %s names %s, but that pilot was never "
                    "reported rescued; ignoring the detail.",
                    _uuid_str,
                    ejectee_unit,
                )
                continue
            if ejectee_unit not in ejected_units:
                logging.warning(
                    "Rescue detail for %s names %s, which did not eject this "
                    "mission; ignoring the detail.",
                    _uuid_str,
                    ejectee_unit,
                )
                continue
            entry = debriefing.unit_map.flight(ejectee_unit)
            if entry is None or entry.pilot is None:
                logging.warning(
                    "Mission reported delivering a survivor from %s, which is "
                    "not a crewed flight in this mission; not resolving their "
                    "fate.",
                    ejectee_unit,
                )
                continue
            logging.info(
                "%s was delivered home by CSAR this mission; their fate is "
                "settled, and the aircraft itself is still lost.",
                entry.pilot.name,
            )
            # An invulnerable player is untouched by losses either way: the
            # loss handler would have left them Active, so delivering them
            # must not bench them either.
            if not (
                entry.pilot.player and self.game.settings.invulnerable_player_pilots
            ):
                # was_player, so a delivered player gets the player recovery
                # time.
                entry.pilot.begin_recovery(csar._recovery_turns(entry.pilot.player))
            delivered.add(id(entry.pilot))
        return delivered

    def commit_air_losses(
        self, debriefing: Debriefing, delivered: set[int] | None = None
    ) -> None:
        delivered = delivered or set()
        csar = CsarService(self.game)
        for loss in debriefing.air_losses.losses:
            self._process_lost_pilot(loss, debriefing, csar, delivered)
            squadron = loss.flight.squadron
            aircraft = loss.flight.unit_type
            available = squadron.owned_aircraft
            if available <= 0:
                logging.error(
                    f"Found killed {aircraft} from {squadron} but that airbase has "
                    "none available."
                )
                continue

            logging.info(f"{aircraft} destroyed from {squadron}")
            squadron.owned_aircraft -= 1
            squadron.destroyed_aircraft += 1

    def _process_lost_pilot(
        self,
        loss: Any,
        debriefing: Debriefing,
        csar: CsarService,
        delivered: set[int] | None = None,
    ) -> None:
        """Decides the fate of a lost aircraft's pilot: safe, downed, or killed.

        Airframe loss accounting is handled by the caller and is unaffected by the
        outcome here.
        """
        pilot = loss.pilot
        if pilot is None:
            return

        # A pilot the mission already delivered home has had their fate settled:
        # they are back with their squadron, and only the airframe is lost here.
        # Checked by identity, not status, because a zero-turn recovery returns
        # the pilot to Active at once.
        if id(pilot) in (delivered or set()):
            return

        # Invulnerable player pilots survive untouched, exactly as before.
        if pilot.player and self.game.settings.invulnerable_player_pilots:
            return

        flight = loss.flight
        if not csar.csar_enabled_for(flight.squadron.player):
            pilot.kill()
            return

        # A real in-mission ejection always produces a downed pilot at the recorded
        # landing position. Otherwise roll the survival chance and scatter near the
        # flight's target (the only position we have for AI/simulated losses).
        ejection_pos = debriefing.ejected_pilot_positions.get(id(pilot))
        if ejection_pos is not None:
            position = ejection_pos
        elif random.randint(1, 100) <= self.game.settings.csar_ejection_chance:
            position = csar.fallback_position_for(flight)
        else:
            pilot.kill()
            return

        # Settles the pilot's fate itself: a downed pilot on the map, or recovered,
        # captured or killed where a rescue was never on the cards.
        csar.down_pilot(flight, pilot, pilot.player, position)

    def commit_intercept_losses(self, debriefing: Debriefing) -> None:
        all_squadrons: list[Squadron] = list(
            self.game.blue.air_wing.iter_squadrons()
        ) + list(self.game.red.air_wing.iter_squadrons())

        # Shared baseline (see fielded_qra_by_squadron): the count actually fielded
        # on alert, matching what the dispatcher was seeded with and what the Lua
        # bounds survivors by, and identical to the debrief report's computation.
        fielded_by_squadron, squadrons_by_id = fielded_qra_by_squadron(all_squadrons)

        if not fielded_by_squadron:
            return

        losses = reconcile_intercept_losses(
            fielded_by_squadron, debriefing.state_data.intercept_survivors
        )
        for squadron_id, loss in losses.items():
            if loss <= 0:
                continue
            squadron = squadrons_by_id.get(squadron_id)
            if squadron is None:
                continue
            logging.info(f"{loss} QRA aircraft lost from {squadron}")
            squadron.owned_aircraft = max(0, squadron.owned_aircraft - loss)
            squadron.lose_pilots(loss)

    @staticmethod
    def _commit_pilot_experience(ato: AirTaskingOrder) -> None:
        for package in ato.packages:
            for flight in package.flights:
                for idx, pilot in enumerate(flight.roster.iter_pilots()):
                    if pilot is None:
                        logging.error(
                            f"Cannot award experience to pilot #{idx} of {flight} "
                            "because no pilot is assigned"
                        )
                        continue
                    pilot.record.missions_flown += 1

    def commit_pilot_experience(self) -> None:
        self._commit_pilot_experience(self.game.blue.ato)
        self._commit_pilot_experience(self.game.red.ato)

    @staticmethod
    def commit_front_line_losses(debriefing: Debriefing) -> None:
        for loss in debriefing.front_line_losses:
            unit_type = loss.unit_type
            control_point = loss.origin
            available = control_point.base.total_units_of_type(unit_type)
            if available <= 0:
                logging.error(
                    f"Found killed {unit_type} from {control_point} but that "
                    "airbase has none available."
                )
                continue

            logging.info(f"{unit_type} destroyed from {control_point}")
            control_point.base.armor[unit_type] -= 1

    @staticmethod
    def commit_motorpool_losses(
        debriefing: Debriefing, events: GameUpdateEvents
    ) -> None:
        for loss in debriefing.motorpool_losses:
            unit_type = loss.unit_type
            control_point = loss.origin
            available = control_point.base.total_units_of_type(unit_type)
            if available <= 0:
                logging.error(
                    f"Found killed motorpool {unit_type} from {control_point} but "
                    "that base has none available."
                )
                continue
            logging.info(f"Motorpool {unit_type} destroyed from {control_point}")
            control_point.base.armor[unit_type] -= 1
            # Refresh the motorpool projection so the depleted TGO is republished
            # in the operation's single accumulator.
            events.update_motorpools_at(control_point)

    @staticmethod
    def commit_convoy_losses(debriefing: Debriefing) -> None:
        for loss in debriefing.convoy_losses:
            unit_type = loss.unit_type
            convoy = loss.convoy
            available = loss.convoy.units.get(unit_type, 0)
            convoy_name = f"convoy from {convoy.origin} to {convoy.destination}"
            if available <= 0:
                logging.error(
                    f"Found killed {unit_type} in {convoy_name} but that convoy has "
                    "none available."
                )
                continue

            logging.info(f"{unit_type} destroyed in {convoy_name}")
            convoy.kill_unit(unit_type)

    @staticmethod
    def commit_cargo_ship_losses(debriefing: Debriefing) -> None:
        for ship in debriefing.cargo_ship_losses:
            logging.info(
                f"All units destroyed in cargo ship from {ship.origin} to "
                f"{ship.destination}."
            )
            ship.kill_all()

    @staticmethod
    def commit_airlift_losses(debriefing: Debriefing) -> None:
        for loss in debriefing.airlift_losses:
            transfer = loss.transfer
            airlift_name = f"airlift from {transfer.origin} to {transfer.destination}"
            for unit_type in loss.cargo:
                try:
                    transfer.kill_unit(unit_type)
                    logging.info(f"{unit_type} destroyed in {airlift_name}")
                except KeyError:
                    logging.exception(
                        f"Found killed {unit_type} in {airlift_name} but that airlift "
                        "has none available."
                    )

    @staticmethod
    def commit_ground_losses(debriefing: Debriefing, events: GameUpdateEvents) -> None:
        for ground_object_loss in debriefing.ground_object_losses:
            ground_object_loss.theater_unit.kill(events)
        for scenery_object_loss in debriefing.scenery_object_losses:
            scenery_object_loss.ground_unit.kill(events)

    @staticmethod
    def commit_damaged_runways(debriefing: Debriefing) -> None:
        for damaged_runway in debriefing.damaged_runways:
            damaged_runway.damage_runway()

    def commit_captures(self, debriefing: Debriefing, events: GameUpdateEvents) -> None:
        for captured in debriefing.base_captures:
            try:
                if captured.captured_by_player.is_blue:
                    self.game.message(
                        f"{captured.control_point} captured!",
                        f"We took control of {captured.control_point}.",
                    )
                else:
                    self.game.message(
                        f"{captured.control_point} lost!",
                        f"The enemy took control of {captured.control_point}.",
                    )

                captured.control_point.capture(
                    self.game, events, captured.captured_by_player
                )
                # After the capture, so the base already belongs to its new owner
                # when we ask whose prisoners these are.
                CsarService(self.game).liberate_prisoners_at(captured.control_point)
            except Exception:
                logging.exception(f"Could not process base capture {captured}")

        for captured in debriefing.base_captures:
            logging.info(f"Will run redeploy for {captured.control_point}")
            self.redeploy_units(captured.control_point)

    def record_carcasses(self, debriefing: Debriefing) -> None:
        for destroyed_unit in debriefing.state_data.destroyed_statics:
            self.game.add_destroyed_units(destroyed_unit)

    def commit_collateral(self, debriefing: Debriefing) -> None:
        """Apply one player-coalition income forfeiture for qualifying KICAS damage."""
        if any(record.qualifies for record in debriefing.collateral_results):
            self.game.blue.mark_collateral_forfeiture(self.game.turn)
            self.game.message(
                "Overlord reprimand",
                "Protected civilian buildings were destroyed by a KICAS flight. "
                "Normal coalition income for this turn is forfeited.",
            )

    def commit_recon_reporting(self, debriefing: Debriefing) -> None:
        """Commit Recon/KICAS reports and executed sorties into intel.

        Player-submitted reports discover or refresh sites. Executed targeted
        sorties refresh already-known sites only - they never discover, and
        they never reveal adjacent sites. Units and sites are already resolved
        against the authoritative unit map by Debriefing.
        """
        turn = self.game.turn
        intel = self.game.intel
        for report in debriefing.recon_site_reports():
            observation = SiteObservation(
                position=report.position,
                units=self._recon_units(report.units, intel.known_site(report.site_id)),
                confirmed_destroyed=self._confirmed_site_destruction(
                    report, debriefing.unit_map
                ),
            )
            intel.report_site(report.site_id, observation, turn)

        for sortie in debriefing.targeted_sorties():
            known = intel.known_site(sortie.site_id)
            if known is None:
                # Execution evidence refreshes existing intelligence only.
                continue
            confirmed_destroyed = self._confirmed_site_destruction(
                sortie, debriefing.unit_map
            )
            if known.discovered_turn == turn and not confirmed_destroyed:
                # A site first discovered this turn keeps the reported roster,
                # including on replay. Previously known sites can be refreshed
                # by sorties; complete destruction evidence remains valid.
                continue
            observed_units = sortie.units
            if known.discovered_turn == turn:
                reported_unit_ids = {unit.unit_id for unit in known.units}
                observed_units = tuple(
                    unit for unit in sortie.units if unit.unit_id in reported_unit_ids
                )
            units = self._recon_units(observed_units, known)
            position = (
                sortie.position if sortie.position is not None else known.position
            )
            intel.refresh_known_site(
                sortie.site_id,
                SiteObservation(
                    position=position,
                    units=units,
                    confirmed_destroyed=confirmed_destroyed,
                ),
                turn,
            )

    @staticmethod
    def _confirmed_site_destruction(
        report: ReportedSiteReport | TargetedSortie, unit_map: UnitMap
    ) -> bool:
        """Require definite dead telemetry for every unit assigned to the site."""
        site_id = report.site_id
        assigned = {
            mapping.theater_unit.id
            for mapping in unit_map.theater_objects.values()
            if mapping.theater_unit.ground_object.id == site_id
        }
        reported = {unit.unit_id: unit for unit in report.units}
        return (
            bool(assigned)
            and assigned == set(reported)
            and all(reported[unit_id].alive is False for unit_id in assigned)
        )

    @staticmethod
    def _recon_units(
        units: tuple[ReportedUnitObservation, ...], known: SiteIntel | None
    ) -> tuple[UnitObservation, ...]:
        """Convert resolved debrief units into intelligence observations.

        Units with unknown alive state remain explicit unknown observations;
        the intelligence model will preserve any prior definite liveness
        evidence instead of guessing alive or dead. Types the runtime could not
        identify keep the previously reported type for that unit when one exists.
        """
        prior_types = (
            {prior.unit_id: prior.unit_type for prior in known.units}
            if known is not None
            else {}
        )
        observations = []
        for unit in units:
            unit_type = unit.unit_type
            if unit_type == UNKNOWN_UNIT_TYPE:
                unit_type = prior_types.get(unit.unit_id, unit_type)
            observations.append(
                UnitObservation(
                    unit_id=unit.unit_id,
                    unit_type=unit_type,
                    alive=unit.alive,
                    health_fraction=unit.health_fraction,
                )
            )
        return tuple(observations)

    def commit_front_line_battle_impact(
        self, debriefing: Debriefing, events: GameUpdateEvents
    ) -> None:
        for cp in self.game.theater.player_points():
            enemy_cps = [e for e in cp.connected_points if e.captured.is_red]
            for enemy_cp in enemy_cps:
                front_line = cp.front_line_with(enemy_cp)
                front_line.update_position()
                events.update_front_line(front_line)

                outcome = resolve_front_line(
                    cp.base.total_armor,
                    enemy_cp.base.total_armor,
                    debriefing.casualty_count(cp),
                    debriefing.casualty_count(enemy_cp),
                    cp.stances[enemy_cp.id],
                    enemy_cp.stances.get(cp.id, CombatStance.DEFENSIVE),
                )

                if outcome.delta == 0.0:
                    self.game.message(
                        "Frontline Report",
                        f"Our ground forces from {cp.name} reached a stalemate "
                        f"with enemy forces from {enemy_cp.name}. {outcome.summary}.",
                    )
                elif outcome.player_won:
                    cp.base.affect_strength(outcome.delta)
                    enemy_cp.base.affect_strength(-outcome.delta)
                    self.game.message(
                        "Frontline Report",
                        f"Our ground forces from {cp.name} are making progress "
                        f"toward {enemy_cp.name}. {outcome.summary}.",
                    )
                else:
                    enemy_cp.base.affect_strength(outcome.delta)
                    cp.base.affect_strength(-outcome.delta)
                    self.game.message(
                        "Frontline Report",
                        f"Our ground forces from {cp.name} are losing ground "
                        f"against enemy forces from {enemy_cp.name}. {outcome.summary}.",
                    )

    def redeploy_units(self, cp: ControlPoint) -> None:
        """ "
        Auto redeploy units to newly captured base
        """
        enemy_connected_cps = [
            ocp for ocp in cp.connected_points if cp.captured != ocp.captured
        ]

        # If the newly captured cp does not have enemy connected cp,
        # then it is not necessary to redeploy frontline units there.
        if len(enemy_connected_cps) == 0:
            return

        ally_connected_cps = [
            ocp
            for ocp in cp.transitive_connected_friendly_destinations()
            if cp.captured == ocp.captured and ocp.base.total_armor
        ]

        settings = cp.coalition.game.settings
        factor = (
            settings.frontline_reserves_factor
            if cp.captured.is_blue
            else settings.frontline_reserves_factor_red
        )

        # From each ally cp, send reinforcements
        for ally_cp in sorted(
            ally_connected_cps,
            key=lambda x: len(
                [cp for cp in x.connected_points if x.captured != cp.captured]
            ),
        ):
            self.redeploy_between(cp, ally_cp)
            if cp.base.total_armor > factor * cp.deployable_front_line_units:
                break

    def redeploy_between(self, destination: ControlPoint, source: ControlPoint) -> None:
        total_units_redeployed = 0
        moved_units = {}

        settings = source.coalition.game.settings
        reserves = max(
            1,
            (
                settings.reserves_procurement_target
                if source.captured.is_blue
                else settings.reserves_procurement_target_red
            ),
        )
        total_units = source.base.total_armor
        reserves_factor = (reserves - 1) / total_units  # slight underestimation

        source_frontline_count = len(
            [cp for cp in source.connected_points if not source.is_friendly_to(cp)]
        )

        move_factor = max(0.0, 1 / (source_frontline_count + 1) - reserves_factor)

        for frontline_unit, count in source.base.armor.items():
            moved_count = int(count * move_factor)
            moved_units[frontline_unit] = moved_count
            total_units_redeployed += moved_count

        destination.base.commission_units(moved_units)
        source.base.commit_losses(moved_units)

        # Also transfer pending deliveries.
        for unit_type, count in list(source.ground_unit_orders.units.items()):
            move_count = int(count * move_factor)
            source.ground_unit_orders.sell({unit_type: move_count})
            destination.ground_unit_orders.order({unit_type: move_count})
            total_units_redeployed += move_count

        if total_units_redeployed > 0:
            self.game.message(
                "Units redeployed",
                f"{total_units_redeployed}  units have been redeployed from "
                f"{source.name} to {destination.name}",
            )
