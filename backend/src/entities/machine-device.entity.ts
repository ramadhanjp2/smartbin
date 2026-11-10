import {
  Column,
  CreateDateColumn,
  Entity,
  Index,
  JoinColumn,
  ManyToOne,
  PrimaryColumn,
} from "typeorm";
import { MachineEntity } from "./machine.entity";

export type MachineDeviceRole = "CONTROLLER" | "CARD_READER";

@Entity("machine_devices")
@Index("uq_machine_devices_machine_role", ["machineId", "role"], {
  unique: true,
})
export class MachineDeviceEntity {
  @PrimaryColumn({ name: "device_id", length: 80 })
  deviceId!: string;

  @Column({ name: "machine_id", type: "varchar", length: 36 })
  machineId!: string;

  @ManyToOne(() => MachineEntity, (machine) => machine.devices, {
    onDelete: "CASCADE",
  })
  @JoinColumn({ name: "machine_id" })
  machine!: MachineEntity;

  @Column({ type: "enum", enum: ["CONTROLLER", "CARD_READER"] })
  role!: MachineDeviceRole;

  @CreateDateColumn({
    name: "created_at",
    precision: 3,
    default: () => "CURRENT_TIMESTAMP(3)",
  })
  createdAt!: Date;
}
