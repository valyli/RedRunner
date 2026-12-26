using System.Collections;
using System.Collections.Generic;
using UnityEngine;

using RedRunner.Characters;
using RedRunner.Utilities;
using RedRunner.Bench;  // EXP-0078 跑测模式钩子

namespace RedRunner.Enemies
{

	public class Mace : Enemy
	{

		[SerializeField]
		protected Collider2D m_Collider2D;
		[SerializeField]
		protected Animator m_Animator;
		[SerializeField]
		protected PathFollower m_PathFollower;
		[SerializeField]
		protected float m_MaulSpeed = 0.5f;
		[SerializeField]
		protected float m_MaulScale = 0.8f;
		[SerializeField]
		protected ParticleSystem m_ParticleSystem;

		public override Collider2D Collider2D {
			get {
				return m_Collider2D;
			}
		}

		protected virtual void Awake ()
		{
			GameManager.OnReset += Reset;
		}

		protected virtual void OnDestroy ()
		{
			GameManager.OnReset -= Reset;
		}

		void Reset ()
		{
			m_Animator.SetTrigger ("Reset");
			m_PathFollower.Stopped = false;
		}

		void OnCollisionEnter2D (Collision2D collision2D)
		{
			Vector2 position = collision2D.contacts [0].point;
			Character character = collision2D.collider.GetComponent<Character> ();
			bool pressable = false;
			for (int i = 0; i < collision2D.contacts.Length; i++) {
				if (!pressable) {
					pressable = (collision2D.contacts [i].normal.y >= 0.8f && collision2D.contacts [i].normal.y <= 1f && m_PathFollower.Velocity.y > m_MaulSpeed) ||
					(collision2D.contacts [i].normal.y <= -0.8f && collision2D.contacts [i].normal.y >= -1f && m_PathFollower.Velocity.y < m_MaulSpeed) ||
					(collision2D.contacts [i].normal.x >= 0.8f && collision2D.contacts [i].normal.x <= 1f && m_PathFollower.Velocity.x < m_MaulSpeed) ||
					(collision2D.contacts [i].normal.x <= -0.8f && collision2D.contacts [i].normal.x >= -1f && m_PathFollower.Velocity.x > m_MaulSpeed);
				} else {
					break;
				}
			}
			if (pressable && character == null && !collision2D.collider.CompareTag ("Player")) {
				Slam (position);
			}
			if (character != null && !character.IsDead.Value) {
				if (pressable) {
					Slam (position);
					if (!BenchHooks.On) {  // 跑测：不压扁角色（不会死、不重生，压扁了会一直扁着；BENCH-CHANGES 10）
					Vector3 scale = character.transform.localScale;
					scale.y = m_MaulScale;
					character.transform.localScale = scale;
					}
				}
				Kill (character);
			}
//			Camera.main.GetComponent<CameraControl> ().Shake (3f, 30, 300f);
		}

		public virtual void Slam (Vector3 position)
		{
			AudioManager.Singleton.PlayMaceSlamSound (transform.position);
			ParticleSystem particle = Instantiate<ParticleSystem> (m_ParticleSystem, position, m_ParticleSystem.transform.rotation);
			Destroy (particle.gameObject, particle.main.duration);
		}

		public override void Kill (Character target)
		{
			if (BenchHooks.Hit (this))  // 跑测：不死，hits+1，狼牙棒照常继续动（BENCH-CHANGES 9）
				return;
			m_PathFollower.Stopped = true;
			target.Die (true);
			m_Animator.SetTrigger ("Smile");
			AudioManager.Singleton.PlaySpikeSound (transform.position);
		}

	}

}